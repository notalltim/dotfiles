{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  testLib = import ./_lib.nix { inherit inputs pkgs; };

  # Disko script targeting /dev/vdb with baseline.disk + baseline.impermanence enabled
  # (creates @root, @root-blank, @nix, @persist, @log, @home + LUKS2 tuning).
  impermanenceDiskoSystem = inputs.nixpkgs.lib.nixosSystem {
    inherit pkgs;
    modules = [
      inputs.disko.nixosModules.default
      inputs.impermanence.nixosModules.impermanence
      inputs.lanzaboote.nixosModules.lanzaboote
      ../config/nixos/disk.nix
      ../config/nixos/impermanence
      ../config/nixos/secureboot.nix
      {
        baseline = {
          disk = {
            enable = true;
            device = "/dev/vdb";
            espSize = "512M";
            luksPasswordFile = "/tmp/disko-luks.key";
          };
          secureboot.enable = true;
          impermanence.enable = true;
        };
        system.stateVersion = "25.05";
      }
    ];
  };
  impermanenceDiskoScript = impermanenceDiskoSystem.config.system.build.diskoScript;
in
pkgs.testers.runNixOSTest {
  name = "bootstrap-impermanence";

  nodes = {
    target = { pkgs, ... }: {
      imports = [
        inputs.agenix.nixosModules.default
        inputs.disko.nixosModules.default
        inputs.impermanence.nixosModules.impermanence
        inputs.lanzaboote.nixosModules.lanzaboote
        ../config/nixos/disk.nix
        ../config/nixos/impermanence
        ../config/nixos/secureboot.nix
      ];

      # Host PQ age identity lives on /persist (neededForBoot = true) so strict PQ
      # agenix decrypts reliably on every boot after @root is wiped.
      age = {
        identityPaths = [ "/persist/etc/agenix/target.agekey" ];
        ageBin = "${pkgs.writeShellScript "age-pq-strict" ''
          export AGE_PQC_REQUIRED=YES
          exec ${pkgs.age}/bin/age "$@"
        ''}";
        secrets.bootstrap-check.file = ./fixtures/test-secret.age;
      };

      baseline = {
        disk = {
          enable = true;
          device = "/dev/vda";
          espSize = "512M";
          luksPasswordFile = "/tmp/disko-luks.key";
        };
        secureboot.enable = true;
        impermanence = {
          enable = true;
          keepOldRootsDays = 14;
        };
      };

      users.users.alice = {
        isNormalUser = true;
        group = "users";
      };

      boot.loader.timeout = 0;
      system.switch.enable = true;

      virtualisation = {
        memorySize = 2048;
        cores = 2;
        directBoot.enable = false;
        mountHostNixStore = false;
        fileSystems = lib.mkForce { };
        useDefaultFilesystems = false;
        useEFIBoot = true;
        efi.OVMF = pkgs.OVMFFull;
        tpm.enable = true;
      };

      system.stateVersion = "25.05";
    };

    installer = { nodes, pkgs, ... }: {
      system.nixos.variant_id = "installer";

      virtualisation = {
        memorySize = 2048;
        cores = 2;
        useEFIBoot = true;
        efi.OVMF = pkgs.OVMFFull;
        tpm.enable = true;
        additionalPaths = [
          nodes.target.system.build.toplevel
          impermanenceDiskoScript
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
        bootstrap
        btrfs-progs
        cryptsetup
        jq
        rage
        systemd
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
      import os
      import subprocess
      import tempfile

      BOOTSTRAP_PASS = "impermanence-test-pass"
      TPM_PIN = "246810"

      tmp_dir = tempfile.mkdtemp(prefix="bootstrap-impermanence-")
      target_disk = os.path.join(tmp_dir, "target.qcow2")
      shared_swtpm = os.path.join(tmp_dir, "swtpm-shared")

      subprocess.run(
        ["${qemuImg}", "create", "-f", "qcow2", target_disk, "8G"],
        check=True,
      )

      with subtest("1. Install impermanent Btrfs + LUKS2 + Lanzaboote system via bootstrap --local"):
        os.environ["NIX_SWTPM_DIR"] = shared_swtpm
        os.environ["QEMU_OPTS"] = f"-drive file={target_disk},if=virtio,cache=writeback,werror=report,format=qcow2"
        installer.start()
        installer.wait_for_unit("multi-user.target")

        installer.succeed(f"printf '%s' '{BOOTSTRAP_PASS}' > /tmp/bootstrap.pass && chmod 600 /tmp/bootstrap.pass")
        installer.succeed(
          "mkdir -p /tmp/stage/persist/etc/agenix && chmod 700 /tmp/stage/persist/etc/agenix && "
          "AGE_PQC_REQUIRED=YES rage -d -i ${testLib.fixturesDir}/test-master.agekey ${testLib.fixturesDir}/target.age > /tmp/stage/persist/etc/agenix/target.agekey && "
          "chmod 600 /tmp/stage/persist/etc/agenix/target.agekey"
        )

        installer.succeed(
          "bootstrap --local "
          "--store-paths ${impermanenceDiskoScript} ${targetToplevel} "
          "--disk /dev/vdb "
          "--extra-files-dir /tmp/stage "
          "--bootstrap-password-file /tmp/bootstrap.pass "
          "--recovery-key-out /tmp/recovery.key "
          "--skip-secrets "
          "--no-reboot "
          "--yes "
          "target"
        )

        # Verify disko postCreateHook created read-only @root-blank and all subvolumes exist
        installer.succeed("mountpoint -q /mnt/persist && mountpoint -q /mnt/var/log && mountpoint -q /mnt/home")
        installer.succeed(
          "mkdir -p /tmp/btrfs-top && mount -o subvol=/ /dev/mapper/cryptroot /tmp/btrfs-top && "
          "btrfs property get -ts /tmp/btrfs-top/@root-blank ro | grep -q 'ro=true' && "
          "umount /tmp/btrfs-top"
        )

        recovery_key = installer.succeed("cat /tmp/recovery.key").strip()
        assert len(recovery_key) >= 32, f"Expected valid recovery key, got: {recovery_key!r}"

        installer.succeed("umount -R /mnt && cryptsetup close cryptroot && sync")
        installer.shutdown()
        os.environ.pop("QEMU_OPTS", None)

      os.environ["NIX_DISK_IMAGE"] = target_disk
      os.environ["NIX_SWTPM_DIR"] = shared_swtpm

      with subtest("2. Boot 1 -> Boot 2: Btrfs rollback + Lanzaboote auto-enroll + Secure Boot active"):
        target.start(allow_reboot=True)
        target.wait_for_console_text(r"Please enter (passphrase|recovery key)|Starting password query on /dev/ttyS0")
        target.send_console(f"{BOOTSTRAP_PASS}\n")
        target.connect()

        target.wait_for_console_text("Run /init as init process")
        target.wait_for_console_text(r"Please enter (passphrase|recovery key)|Starting password query on /dev/ttyS0")
        target.send_console(f"{BOOTSTRAP_PASS}\n")
        target.connected = False
        target.connect()
        target.wait_for_unit("multi-user.target")

      with subtest("3. Boot 2: Verify LUKS2/Btrfs tuning, Secure Boot, agenix from /persist, seed ephemeral vs persistent markers, enroll TPM2+PIN"):
        bootctl_status = target.succeed("bootctl status")
        assert "Secure Boot: enabled (user)" in bootctl_status, f"Secure Boot not enabled:\n{bootctl_status}"

        # Verify LUKS2 PQ cipher (AES-256-XTS = 512-bit key) & performance flags
        luks_status = target.succeed("cryptsetup status cryptroot")
        print(luks_status)
        for expected in [
          "cipher:  aes-xts-plain64",
          "keysize: 512 [bits]",
          "discards",
          "no_read_workqueue",
          "no_write_workqueue",
          "sector size:  4096",
        ]:
          assert expected in luks_status, f"Missing expected LUKS2 setting {expected!r}:\n{luks_status}"

        # Verify Btrfs mount options & subvolumes
        root_opts = target.succeed("findmnt -n -o OPTIONS /").strip()
        print(f"root mount options: {root_opts}")
        for expected in ["noatime", "compress=zstd:1", "discard=async", "space_cache=v2"]:
          assert expected in root_opts, f"Missing Btrfs option {expected!r} in: {root_opts}"
        target.succeed("mountpoint -q /persist && mountpoint -q /var/log && mountpoint -q /home && mountpoint -q /nix")
        target.succeed("systemctl list-timers --all | grep -q btrfs-scrub")

        # Verify agenix decrypted host secret from /persist/etc/ssh/...
        assert target.succeed("cat /run/agenix/bootstrap-check").strip() == "bootstrap-agenix-works"

        # Record machine-id, create an ephemeral marker on / and a persistent marker on /home
        machine_id_boot2 = target.succeed("cat /etc/machine-id").strip()
        assert len(machine_id_boot2) == 32, f"Unexpected machine-id: {machine_id_boot2!r}"
        target.succeed("echo 'ephemeral-data' > /ephemeral-marker")
        target.succeed("mkdir -p /home/alice && echo 'keep-this' > /home/alice/persistent-marker")

        # Bind TPM2 + PIN to pcrlock policy and wipe temporary bootstrap passphrase
        target.wait_for_unit("systemd-pcrlock-make-policy.service")
        target.succeed(
          f"printf '%s' '{BOOTSTRAP_PASS}' > /tmp/unlock.key && chmod 600 /tmp/unlock.key && "
          f"printf '%s' '{TPM_PIN}' > /tmp/pin.txt && chmod 600 /tmp/pin.txt"
        )
        target.succeed(
          "baseline-enroll-tpm --unlock-key-file /tmp/unlock.key --tpm-pin-file /tmp/pin.txt --wipe-password"
        )
        target.succeed("rm -f /tmp/unlock.key /tmp/pin.txt")

      with subtest("4. Boot 3 (TPM2 + PIN): Verify @root wiped, @old_roots backup kept, /persist + /home + /var/lib/sbctl + machine-id survived"):
        target.shutdown()
        target.start()
        target.wait_for_console_text(r"Please enter LUKS2 token PIN|Please enter TPM2 PIN|Starting password query on /dev/ttyS0")
        target.send_console(f"{TPM_PIN}\n")
        target.wait_for_unit("multi-user.target")

        # Ephemeral file on / MUST be gone after Btrfs rollback!
        target.fail("test -e /ephemeral-marker")

        # Previous root snapshot MUST be preserved under @old_roots/ with ephemeral-marker inside!
        old_marker = target.succeed(
          "mkdir -p /tmp/btrfs-top && mount -o subvol=/ /dev/mapper/cryptroot /tmp/btrfs-top && "
          "cat /tmp/btrfs-top/@old_roots/*/ephemeral-marker && "
          "umount /tmp/btrfs-top"
        ).strip()
        assert old_marker == "ephemeral-data", f"Expected old_roots snapshot to hold marker, got: {old_marker!r}"

        # Persistent @home, /etc/machine-id, Lanzaboote /var/lib/sbctl, and agenix MUST survive!
        assert target.succeed("cat /home/alice/persistent-marker").strip() == "keep-this"
        machine_id_boot3 = target.succeed("cat /etc/machine-id").strip()
        assert machine_id_boot3 == machine_id_boot2, f"machine-id changed across reboot: {machine_id_boot2} != {machine_id_boot3}"
        assert "Secure Boot: enabled (user)" in target.succeed("bootctl status")
        assert target.succeed("cat /run/agenix/bootstrap-check").strip() == "bootstrap-agenix-works"
        target.succeed("test -d /var/lib/sbctl/keys")

      with subtest("5. Boot 4 (Dead TPM fallback): Recovery key unlocks impermanent root cleanly"):
        target.shutdown()
        os.environ["NIX_SWTPM_DIR"] = os.path.join(tmp_dir, "swtpm-dead-tpm")
        target.start()
        target.wait_for_console_text(r"Please enter LUKS2 token PIN|Starting password query on /dev/ttyS0")
        target.send_console(f"{TPM_PIN}\n")
        target.wait_for_console_text("TPM key integrity check failed")
        target.wait_for_console_text(r"Please enter TPM2 PIN|Starting password query on /dev/ttyS0")
        target.send_console(f"{TPM_PIN}\n")
        target.wait_for_console_text("TPM key integrity check failed")
        target.wait_for_console_text(r"Please enter (passphrase|recovery key)|Starting password query on /dev/ttyS0")
        target.send_console(f"{recovery_key}\n")
        target.wait_for_unit("multi-user.target")

        assert target.succeed("cat /home/alice/persistent-marker").strip() == "keep-this"
        assert target.succeed("cat /run/agenix/bootstrap-check").strip() == "bootstrap-agenix-works"
        target.shutdown()
    '';
}
