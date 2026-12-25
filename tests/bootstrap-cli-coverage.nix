{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  testLib = import ./_lib.nix { inherit inputs pkgs; };

  # Minimal repo slice exposed to the offline test flake inside the VM so
  # `bootstrap --flake` executes the real nix eval introspection against our
  # actual config/nixos/{disk.nix,secureboot.nix,facter/} and config/shared/* modules,
  # plus the committed test-only age fixtures.
  repoConfigSlice = pkgs.runCommand "repo-config-slice" { } ''
    mkdir -p $out/config/nixos $out/config/shared $out/tests
    cp ${../config/nixos/disk.nix} $out/config/nixos/disk.nix
    cp ${../config/nixos/secureboot.nix} $out/config/nixos/secureboot.nix
    cp ${../config/nixos/ssh.nix} $out/config/nixos/ssh.nix
    cp -r ${../config/nixos/facter} $out/config/nixos/facter
    cp ${../config/shared/hostspec.nix} $out/config/shared/hostspec.nix
    cp ${../config/shared/userspec.nix} $out/config/shared/userspec.nix
    cp ${../config/shared/lib.nix} $out/config/shared/lib.nix
    cp -r ${../config/shared/secrets} $out/config/shared/secrets
    cp -r ${./fixtures} $out/tests/fixtures
  '';
in
pkgs.testers.runNixOSTest {
  name = "bootstrap-cli-coverage";

  nodes = {
    # Minimal target system with an `alice` user so per-user SSH key staging +
    # chown can be verified on /mnt after installation.
    target = { ... }: {
      imports = [
        inputs.disko.nixosModules.default
        inputs.lanzaboote.nixosModules.lanzaboote
        ../config/nixos/disk.nix
        ../config/nixos/secureboot.nix
      ];

      baseline = {
        disk = {
          enable = true;
          device = "/dev/vda";
          espSize = "512M";
          luksPasswordFile = "/tmp/disko-luks.key";
        };
        secureboot.enable = true;
      };

      users.users.alice = {
        isNormalUser = true;
        group = "users";
      };

      boot.loader.timeout = 0;
      system.switch.enable = true;
      virtualisation.memorySize = 2048;
      system.stateVersion = "25.05";
    };

    # VM running all CLI, flake-eval, facter, rage/agenix, prompt, and
    # baseline-enroll-tpm negative/fallback tests offline.
    runner = { nodes, pkgs, ... }: {
      imports = [
        inputs.lanzaboote.nixosModules.lanzaboote
        inputs.disko.nixosModules.default
        ../config/nixos/disk.nix
        ../config/nixos/secureboot.nix
      ];

      # Enable baseline.secureboot (without measuredBoot) purely so the VM has
      # baseline-enroll-tpm on PATH to test its safety guards & --enroll-recovery-key.
      baseline.secureboot.enable = true;
      boot.lanzaboote = {
        autoGenerateKeys.enable = false;
        autoEnrollKeys.enable = false;
        measuredBoot.enable = false;
      };
      boot.loader.external.enable = lib.mkForce false;

      virtualisation = {
        memorySize = 2048;
        cores = 2;
        useEFIBoot = true;
        efi.OVMF = pkgs.OVMFFull;
        tpm.enable = true;
        additionalPaths = [
          nodes.target.system.build.toplevel
          testLib.installerDiskoScript
          repoConfigSlice
          inputs.nixpkgs.outPath
          inputs.disko.outPath
          inputs.lanzaboote.outPath
          inputs.agenix.outPath
          inputs.agenix-rekey.outPath
          inputs.import-tree.outPath
        ];
      };

      nix.settings = {
        substituters = lib.mkForce [ ];
        experimental-features = [
          "nix-command"
          "flakes"
        ];
      };

      environment.systemPackages = with pkgs; [
        age
        bootstrap
        cryptsetup
        git
        jq
        nixos-facter
        openssh
        rage
        systemd
        util-linux
      ];

      system.stateVersion = "25.05";
    };
  };

  testScript =
    { nodes, ... }:
    let
      targetToplevel = nodes.target.system.build.toplevel;
      qemuImg = "${nodes.target.virtualisation.qemu.package}/bin/qemu-img";
    in
    ''
      import json
      import os
      import subprocess
      import tempfile

      tmp_dir = tempfile.mkdtemp(prefix="bootstrap-cli-cov-")
      target_disk = os.path.join(tmp_dir, "target.qcow2")

      subprocess.run(
        ["${qemuImg}", "create", "-f", "qcow2", target_disk, "8G"],
        check=True,
      )

      os.environ["QEMU_OPTS"] = f"-drive file={target_disk},if=virtio,cache=writeback,werror=report,format=qcow2"
      runner.start()
      runner.wait_for_unit("multi-user.target")

      with subtest("1. --new-host scaffolds valid, git-staged Nix host files (explicit --disk and facter default)"):
        runner.succeed("mkdir -p /tmp/scaffold && git -C /tmp/scaffold init -q")
        runner.succeed(
          "bootstrap --local --flake /tmp/scaffold --new-host --disk /dev/vdb --user alice --desktop headless newbox"
        )
        for f in ["flake-module.nix", "default.nix", "host.nix", "config.nix"]:
          path = f"/tmp/scaffold/hosts/newbox/{f}"
          runner.succeed(f"test -f {path}")
          runner.succeed(f"nix-instantiate --parse {path} >/dev/null")
        runner.succeed("grep -q 'baseline.hosts.newbox.path = ./.;' /tmp/scaffold/hosts/newbox/flake-module.nix")
        runner.succeed("grep -q '/dev/vdb' /tmp/scaffold/hosts/newbox/config.nix")
        runner.succeed("grep -q 'alice' /tmp/scaffold/hosts/newbox/host.nix")
        runner.succeed("grep -q 'headless' /tmp/scaffold/hosts/newbox/host.nix")
        staged = runner.succeed("git -C /tmp/scaffold diff --cached --name-only")
        assert "hosts/newbox/config.nix" in staged, f"Expected staged host files, got: {staged}"

        # Without --disk, scaffold omits device so hardware.facter auto-detects single internal disks
        runner.succeed("bootstrap --local --flake /tmp/scaffold --new-host autobox")
        runner.succeed("nix-instantiate --parse /tmp/scaffold/hosts/autobox/config.nix >/dev/null")
        runner.fail("grep -q 'device =' /tmp/scaffold/hosts/autobox/config.nix")

        # Verify import-tree auto-discovers both scaffolded flake-module.nix files (and nothing else)
        discovered = json.loads(
          runner.succeed(
            "nix eval --json --impure --expr '"
            "map toString (((import ${inputs.import-tree.outPath}).match \".*/flake-module\\\\.nix\").leaves /tmp/scaffold)'"
          )
        )
        assert sorted(discovered) == [
          "/tmp/scaffold/hosts/autobox/flake-module.nix",
          "/tmp/scaffold/hosts/newbox/flake-module.nix",
        ], f"Unexpected import-tree discovery result: {discovered}"

        # Duplicate --new-host refuses to overwrite existing host directory
        out = runner.fail("bootstrap --local --flake /tmp/scaffold --new-host autobox 2>&1")
        assert "already exists" in out, f"Expected already exists error, got: {out}"

      with subtest("2. Safety guards: CLI arg bounds, --disk in flake mode, non-root, confirmation abort, password mismatch"):
        # Missing option arguments fail cleanly instead of unbound variable crash
        out = runner.fail("bootstrap --remote 2>&1")
        assert "requires 1 argument(s)" in out, f"Expected clean arg error, got: {out}"
        out = runner.fail("bootstrap --local --store-paths /bin/true 2>&1")
        assert "requires 2 argument(s)" in out, f"Expected clean arg error, got: {out}"
        out = runner.fail("baseline-enroll-tpm --device 2>&1")
        assert "requires an argument" in out, f"Expected clean arg error, got: {out}"

        # Non-root guard in --local mode
        out = runner.fail("su nobody -s /bin/sh -c 'bootstrap --local --store-paths /bin/true /bin/true --skip-secrets --bootstrap-password-file /dev/null --yes testbox' 2>&1")
        assert "must be run as root" in out, f"Expected non-root error, got: {out}"

        # Interactive confirmation abort on wrong host name
        runner.succeed("printf 'secret' > /tmp/pass.txt && chmod 600 /tmp/pass.txt")
        out = runner.fail(
          "printf 'wronghost\\n' | bootstrap --local "
          "--store-paths ${testLib.installerDiskoScript} ${targetToplevel} "
          "--bootstrap-password-file /tmp/pass.txt --skip-secrets --no-reboot testbox 2>&1"
        )
        assert "Aborted." in out, f"Expected Aborted on wrong confirmation, got: {out}"

        # Interactive --backup-password mismatch
        out = runner.fail(
          "printf 'pass-one\\npass-two\\n' | bootstrap --local "
          "--store-paths ${testLib.installerDiskoScript} ${targetToplevel} "
          "--backup-password --skip-secrets --no-reboot --yes testbox 2>&1"
        )
        assert "Passphrases did not match" in out, f"Expected mismatch error, got: {out}"

      with subtest("3. Real flake introspection (nix eval) + nixos-facter capture + rage host/user secret decryption + auto-generated passphrase + --skip-recovery-key"):
        # Build a real self-contained git-tracked offline flake in /tmp/real-flake
        # using the committed Nix-managed test age key & encrypted host/user fixtures.
        runner.succeed(
          "mkdir -p /tmp/real-flake/hosts/testbox && git -C /tmp/real-flake init -q && "
          "cp ${./fixtures/target.age} /tmp/real-flake/hosts/testbox/testbox.age && "
          "cp ${./fixtures/target.pub} /tmp/real-flake/hosts/testbox/testbox.pub && "
          "cp ${./fixtures/alice.age} /tmp/real-flake/hosts/testbox/alice.age && "
          "cp ${./fixtures/alice.pub} /tmp/real-flake/hosts/testbox/alice.pub"
        )
        master_pub = runner.succeed("cat ${./fixtures/test-master.pub}").strip()

        # Write a real flake.nix pointing only at local /nix/store paths (100% offline,
        # no transitive sub-flake resolution).
        runner.succeed(
          """cat > /tmp/real-flake/flake.nix <<'EOF'
      {
        inputs = {
          nixpkgs.url = "path:${inputs.nixpkgs.outPath}";
          disko = { url = "path:${inputs.disko.outPath}"; flake = false; };
          lanzaboote = { url = "path:${inputs.lanzaboote.outPath}"; flake = false; };
          agenix = { url = "path:${inputs.agenix.outPath}"; flake = false; };
          agenix-rekey = { url = "path:${inputs.agenix-rekey.outPath}"; flake = false; };
          repoConfig = { url = "path:${repoConfigSlice}"; flake = false; };
        };
        outputs = { nixpkgs, disko, lanzaboote, agenix, agenix-rekey, repoConfig, ... }: {
          nixosConfigurations.testbox = nixpkgs.lib.nixosSystem {
            system = "x86_64-linux";
            modules = [
              (import "''${disko}/module.nix")
              (import "''${lanzaboote}/nix/modules/lanzaboote.nix")
              (import "''${agenix}/modules/age.nix")
              (import "''${agenix-rekey}/modules/agenix-rekey.nix" nixpkgs)
              (import "''${repoConfig}/config/shared/lib.nix")
              (import "''${repoConfig}/config/shared/secrets")
              (import "''${repoConfig}/config/shared/hostspec.nix")
              (import "''${repoConfig}/config/shared/userspec.nix")
              (import "''${repoConfig}/config/nixos/disk.nix")
              (import "''${repoConfig}/config/nixos/secureboot.nix")
              (import "''${repoConfig}/config/nixos/ssh.nix")
              (import "''${repoConfig}/config/nixos/facter")
              { _module.args.repoConfig = repoConfig; }
              ./hosts/testbox/config.nix
            ];
          };
        };
      }
      EOF"""
        )

        runner.succeed(
          f"""cat > /tmp/real-flake/hosts/testbox/config.nix <<'EOF'
      {{ baselineLib, repoConfig, ... }}:
      {{
        baseline = {{
          users.alice = {{
            username = "alice";
            fullName = "Alice Test";
          }};
          host = {{
            name = "testbox";
            hostname = "testbox";
            hostPath = ./.;
            platform = "nixos";
            desktopEnvironment = "headless";
          }};
          disk = {{
            enable = true;
            device = "/dev/vdb";
            espSize = "512M";
          }};
          secureboot.enable = true;
        }};
        age = {{
          identityPaths = [ "/etc/agenix/testbox.agekey" ];
          rekey.masterIdentities = [
            {{
              identity = baselineLib.mkPathReproducible (repoConfig + "/tests/fixtures/test-master.agekey");
              pubkey = "{master_pub}";
            }}
          ];
        }};
        services.openssh.enable = true;
        system.stateVersion = "25.05";
      }}
      EOF"""
        )
        runner.succeed("git -C /tmp/real-flake add -A")

        # --disk override is rejected in flake mode so confirmation prompt never disagrees with disko
        out = runner.fail(
          "bootstrap --local --flake /tmp/real-flake --disk /dev/sda --yes testbox 2>&1"
        )
        assert "--disk cannot override baseline.disk.device in flake mode" in out, f"Expected --disk flake error, got: {out}"

        # Verify facter.nix single-disk auto-detection (ignores USB stick, selects internal NVMe by-id)
        # and multi-disk ambiguity error using a synthetic facter report.
        runner.succeed(
          """cat > /tmp/facter-single.json <<'EOF'
      {
        "version": 1,
        "system": "x86_64-linux",
        "hardware": {
          "disk": [
            {
              "model": "Test NVMe",
              "driver": "nvme",
              "unix_device_names": ["/dev/disk/by-id/nvme-Test_1", "/dev/nvme0n1"],
              "bus_type": { "name": "NVME" }
            },
            {
              "model": "Installer USB",
              "driver": "usb-storage",
              "unix_device_names": ["/dev/disk/by-id/usb-Installer-0:0", "/dev/sda"],
              "bus_type": { "name": "SCSI" }
            }
          ]
        }
      }
      EOF
      cat > /tmp/facter-multi.json <<'EOF'
      {
        "version": 1,
        "system": "x86_64-linux",
        "hardware": {
          "disk": [
            {
              "model": "NVMe A",
              "driver": "nvme",
              "unix_device_names": ["/dev/disk/by-id/nvme-A", "/dev/nvme0n1"]
            },
            {
              "model": "NVMe B",
              "driver": "nvme",
              "unix_device_names": ["/dev/disk/by-id/nvme-B", "/dev/nvme1n1"]
            }
          ]
        }
      }
      EOF"""
        )
        auto_dev = runner.succeed(
          "nix eval --raw --impure --expr '"
          "let eval = import ${inputs.nixpkgs.outPath}/nixos/lib/eval-config.nix { system = \"x86_64-linux\"; modules = ["
          " (import ${inputs.disko.outPath}/module.nix)"
          " ${repoConfigSlice}/config/nixos/disk.nix"
          " ${repoConfigSlice}/config/nixos/facter"
          " { hardware.facter = { enable = true; reportPath = /tmp/facter-single.json; }; baseline.disk.enable = true; system.stateVersion = \"25.05\"; }"
          "]; }; in eval.config.baseline.disk.device'"
        ).strip()
        assert auto_dev == "/dev/disk/by-id/nvme-Test_1", f"Expected facter auto-detected NVMe by-id, got: {auto_dev!r}"

        multi_err = runner.fail(
          "nix eval --raw --impure --expr '"
          "let eval = import ${inputs.nixpkgs.outPath}/nixos/lib/eval-config.nix { system = \"x86_64-linux\"; modules = ["
          " (import ${inputs.disko.outPath}/module.nix)"
          " ${repoConfigSlice}/config/nixos/disk.nix"
          " ${repoConfigSlice}/config/nixos/facter"
          " { hardware.facter = { enable = true; reportPath = /tmp/facter-multi.json; }; baseline.disk.enable = true; system.stateVersion = \"25.05\"; }"
          "]; }; in eval.config.disko.devices.disk.main.device' 2>&1"
        )
        assert "ambiguous" in multi_err and "/dev/disk/by-id/nvme-A" in multi_err and "/dev/disk/by-id/nvme-B" in multi_err, (
          f"Expected multi-disk ambiguity error listing detected disks, got: {multi_err}"
        )

        # Verify facter/ hardware derivation (hybrid Intel+NVIDIA PRIME bus IDs,
        # Pascal open=false, battery-saver specialisation, laptop power/bolt/qmk,
        # and SMBIOS quirks).
        runner.succeed(
          """cat > /tmp/facter-laptop.json <<'EOF'
      {
        "version": 1,
        "system": "x86_64-linux",
        "virtualisation": "none",
        "smbios": {
          "system": { "manufacturer": "Dell Inc.", "product": "XPS 15 9570" },
          "chassis": [{ "chassis_type": { "name": "Notebook" } }]
        },
        "hardware": {
          "cpu": [{ "vendor_name": "GenuineIntel", "family": 6, "model": 158 }],
          "graphics_card": [
            { "vendor": { "value": 4318 }, "device": { "value": 7308 }, "sysfs_bus_id": "0000:01:00.0" },
            { "vendor": { "value": 32902 }, "device": { "value": 16027 }, "sysfs_bus_id": "0000:00:02.0" }
          ],
          "pci": [{ "driver": "thunderbolt" }],
          "keyboard": [{ "vendor": { "hex": "3434" }, "model": "Keychron Q1" }]
        }
      }
      EOF"""
        )
        hw_json = runner.succeed(
          "nix eval --json --impure --expr '"
          "let eval = import ${inputs.nixpkgs.outPath}/nixos/lib/eval-config.nix { system = \"x86_64-linux\"; modules = ["
          " (import ${inputs.disko.outPath}/module.nix)"
          " (import ${inputs.lanzaboote.outPath}/nix/modules/lanzaboote.nix)"
          " ${repoConfigSlice}/config/nixos/disk.nix"
          " ${repoConfigSlice}/config/nixos/secureboot.nix"
          " ${repoConfigSlice}/config/nixos/facter"
          " { hardware.facter = { enable = true; reportPath = /tmp/facter-laptop.json; }; baseline.secureboot.enable = true; system.stateVersion = \"25.05\"; }"
          "]; }; c = eval.config; in {"
          " intelBus = c.hardware.nvidia.prime.intelBusId;"
          " nvidiaBus = c.hardware.nvidia.prime.nvidiaBusId;"
          " offload = c.hardware.nvidia.prime.offload.enable;"
          " nvOpen = c.hardware.nvidia.open;"
          " specs = builtins.attrNames c.specialisation;"
          " bolt = c.services.hardware.bolt.enable;"
          " tlp = c.services.tlp.enable;"
          " thermald = c.services.thermald.enable;"
          " qmk = c.hardware.keyboard.qmk.enable;"
          " measuredBoot = c.boot.lanzaboote.measuredBoot.enable;"
          " params = c.boot.kernelParams;"
          "}'"
        )
        hw = json.loads(hw_json)
        assert hw["intelBus"] == "PCI:0:2:0" and hw["nvidiaBus"] == "PCI:1:0:0", f"Unexpected PRIME bus IDs: {hw}"
        assert hw["offload"] is True and hw["nvOpen"] is False, f"Unexpected NVIDIA config: {hw}"
        assert "battery-saver" in hw["specs"], f"Expected battery-saver specialisation: {hw}"
        assert hw["bolt"] and hw["tlp"] and hw["thermald"] and hw["qmk"], f"Unexpected peripheral flags: {hw}"
        assert hw["measuredBoot"] is False and "acpi_rev_override" in hw["params"] and "mem_sleep_default=deep" in hw["params"] and "i915.enable_guc=2" in hw["params"], f"Unexpected quirks/params: {hw}"

        # Run bootstrap with --flake (triggers nixos-facter -> git add -> nix eval --json
        # -> rage decryption of host + alice keys -> interactive auto-generated passphrase
        # via empty Enter -> --skip-recovery-key -> disko + nixos-install + chown alice).
        out = runner.succeed(
          "printf '\\n' | bootstrap --local "
          "--flake /tmp/real-flake "
          "--store-paths ${testLib.installerDiskoScript} ${targetToplevel} "
          "--refresh-facter "
          "--skip-recovery-key "
          "--no-reboot "
          "--yes "
          "testbox"
        )
        print(out)
        assert "Captured and staged hosts/testbox/facter.json" in out
        assert "Generated temporary bootstrap passphrase:" in out
        assert "Staged host identity key" in out
        assert "Staged user identity key for alice" in out

        # Verify facter.json is valid JSON and git-staged
        runner.succeed("jq -e '.system == \"x86_64-linux\"' /tmp/real-flake/hosts/testbox/facter.json >/dev/null")

        # Verify decrypted PQ host & user age identities match committed age1pq1 pubkeys, mode 600, and ownership
        expected_target_pub = runner.succeed("cat ${./fixtures/target.pub}").strip()
        assert expected_target_pub.startswith("age1pq1"), f"Expected PQ host pubkey, got: {expected_target_pub[:24]}"
        actual_target_pub = runner.succeed("rage-keygen -y /mnt/etc/agenix/testbox.agekey").strip()
        assert actual_target_pub == expected_target_pub, f"Host key pubkey mismatch: {actual_target_pub} != {expected_target_pub}"
        runner.succeed("cmp -s ${./fixtures/target.pub} /mnt/etc/agenix/testbox.agekey.pub")
        assert runner.succeed("stat -c '%a' /mnt/etc/agenix/testbox.agekey").strip() == "600"
        assert runner.succeed("stat -c '%a' /mnt/etc/agenix").strip() == "700"

        expected_alice_pub = runner.succeed("cat ${./fixtures/alice.pub}").strip()
        assert expected_alice_pub.startswith("age1pq1"), f"Expected PQ user pubkey, got: {expected_alice_pub[:24]}"
        actual_alice_pub = runner.succeed("rage-keygen -y /mnt/home/alice/.config/agenix/id_testbox.agekey").strip()
        assert actual_alice_pub == expected_alice_pub, f"Alice key pubkey mismatch: {actual_alice_pub} != {expected_alice_pub}"
        runner.succeed("cmp -s ${./fixtures/alice.pub} /mnt/home/alice/.config/agenix/id_testbox.agekey.pub")
        assert runner.succeed("stat -c '%a' /mnt/home/alice/.config/agenix/id_testbox.agekey").strip() == "600"
        assert (
          runner.succeed("nixos-enter --root /mnt -- stat -c '%U:%G' /home/alice/.config/agenix/id_testbox.agekey").strip()
          == "alice:users"
        )
        assert (
          runner.succeed("nixos-enter --root /mnt -- stat -c '%U:%G' /home/alice/.config").strip()
          == "alice:users"
        )

        # Verify PQ OpenSSH server hardening (config/nixos/ssh.nix) evaluated on testbox
        ssh_cfg = json.loads(
          runner.succeed(
            "nix eval --json /tmp/real-flake#nixosConfigurations.testbox.config.services.openssh "
            "--apply 's: { kex = s.settings.KexAlgorithms; ciphers = s.settings.Ciphers; hostKeys = map (k: k.type) s.hostKeys; }'"
          )
        )
        assert "mlkem768x25519-sha256" in ssh_cfg["kex"] and "curve25519-sha256" not in ssh_cfg["kex"], f"Unexpected SSH KEX: {ssh_cfg}"
        assert ssh_cfg["ciphers"] == ["aes256-gcm@openssh.com", "chacha20-poly1305@openssh.com"], f"Unexpected SSH ciphers: {ssh_cfg}"
        assert ssh_cfg["hostKeys"] == ["ed25519"], f"Expected ed25519-only host keys, got: {ssh_cfg}"

        # Verify --skip-recovery-key left ZERO systemd-recovery tokens on the LUKS volume
        luks_meta = json.loads(
          runner.succeed("cryptsetup luksDump /dev/disk/by-partlabel/disk-main-luks --dump-json-metadata")
        )
        token_types = {t.get("type") for t in luks_meta.get("tokens", {}).values()}
        assert "systemd-recovery" not in token_types, f"Expected no recovery token with --skip-recovery-key: {token_types}"

        runner.succeed("umount -R /mnt && cryptsetup close cryptroot")

      with subtest("4. baseline-enroll-tpm negative safety guards & --enroll-recovery-key"):
        runner.succeed(
          "truncate -s 64M /tmp/luks.img && "
          "printf 'loop-bootstrap-pass' > /tmp/loop.pass && chmod 600 /tmp/loop.pass && "
          "printf '987654' > /tmp/loop.pin && chmod 600 /tmp/loop.pin && "
          "losetup /dev/loop0 /tmp/luks.img && "
          "cryptsetup -q luksFormat --type=luks2 --iter-time=1 /dev/loop0 /tmp/loop.pass"
        )

        # Must refuse when UEFI Secure Boot is disabled
        out = runner.fail("baseline-enroll-tpm --device /dev/loop0 2>&1")
        assert "UEFI Secure Boot is not enabled yet" in out, f"Expected SB guard error, got: {out}"

        # Must refuse --wipe-password when no systemd-recovery token exists
        out = runner.fail(
          "baseline-enroll-tpm --device /dev/loop0 --skip-sb-check "
          "--unlock-key-file /tmp/loop.pass --tpm-pin-file /tmp/loop.pin --wipe-password 2>&1"
        )
        assert "Refusing --wipe-password without a standalone recovery key" in out, f"Expected wipe guard, got: {out}"

        # Succeeds with --enroll-recovery-key --recovery-key-out --wipe-password
        runner.succeed(
          "baseline-enroll-tpm --device /dev/loop0 --skip-sb-check "
          "--enroll-recovery-key --recovery-key-out /tmp/enrolled-rec.key "
          "--unlock-key-file /tmp/loop.pass --tpm-pin-file /tmp/loop.pin --wipe-password"
        )

        enrolled_rec = runner.succeed("cat /tmp/enrolled-rec.key").strip()
        assert len(enrolled_rec) >= 32, f"Invalid recovery key: {enrolled_rec!r}"

        loop_meta = json.loads(runner.succeed("cryptsetup luksDump /dev/loop0 --dump-json-metadata"))
        token_types = {t.get("type") for t in loop_meta.get("tokens", {}).values()}
        assert "systemd-recovery" in token_types and "systemd-tpm2" in token_types
        assert len(loop_meta.get("keyslots", {})) == 2

        # Confirm the recovery key generated by baseline-enroll-tpm validly unlocks /dev/loop0
        runner.succeed(f"printf '%s' '{enrolled_rec}' | cryptsetup open --test-passphrase /dev/loop0 -")
        runner.succeed("losetup -d /dev/loop0")

      runner.shutdown()
    '';
}
