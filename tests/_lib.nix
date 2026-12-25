{ inputs, pkgs }:
let
  inherit (pkgs) lib;

  # Deterministic test Ed25519 keypair used for SSH between controller <-> target
  # and as a sample staged host identity secret verified after installation.
  testSshKey = pkgs.runCommand "bootstrap-test-ssh-key" { nativeBuildInputs = [ pkgs.openssh ]; } ''
    mkdir -p $out
    ssh-keygen -t ed25519 -N "" -C "bootstrap-test" -f $out/id_ed25519
  '';

  # Reusable disko script targeting /dev/vdb (the blank target disk attached to
  # installer / remote target VMs) using the repository's real baseline.disk module.
  installerDiskoSystem = inputs.nixpkgs.lib.nixosSystem {
    inherit pkgs;
    modules = [
      inputs.disko.nixosModules.default
      ../config/nixos/disk.nix
      {
        baseline.disk = {
          enable = true;
          device = "/dev/vdb";
          espSize = "512M";
          luksPasswordFile = "/tmp/disko-luks.key";
        };
        system.stateVersion = "25.05";
      }
    ];
  };
  installerDiskoScript = installerDiskoSystem.config.system.build.diskoScript;

  # Reusable target NixOS VM node that boots strictly from the freshly installed
  # disk under OVMF (OVMFFull with TCG TPM2 + Secure Boot Setup Mode) and swtpm.
  mkTargetNode = { pkgs, ... }: {
    imports = [
      inputs.agenix.nixosModules.default
      inputs.disko.nixosModules.default
      inputs.lanzaboote.nixosModules.lanzaboote
      ../config/nixos/disk.nix
      ../config/nixos/secureboot.nix
    ];

    age = {
      identityPaths = [ "/etc/agenix/target.agekey" ];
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

  # Offline kexec installer tarball built purely from nixpkgs so nixos-anywhere's
  # kexec phase (bootstrapping from an existing running NixOS install) can be
  # tested completely offline inside the Nix sandbox.
  kexecSystem = inputs.nixpkgs.lib.nixosSystem {
    inherit pkgs;
    modules = [
      ({ modulesPath, ... }: {
        imports = [
          "${modulesPath}/installer/netboot/netboot-minimal.nix"
          "${modulesPath}/profiles/qemu-guest.nix"
        ];

        system.nixos.variant_id = "installer";

        networking = {
          hostName = "kexec-installer";
          useDHCP = false;
          firewall.enable = false;
          # Deliberately assign a DIFFERENT IPv4 address than existing_nixos (192.168.1.2)
          # to simulate a DHCP IPv4 lease change across kexec and prove bootstrap's
          # automatic EUI-64 fe80:: link-local pinning survives it seamlessly.
          interfaces.eth1.ipv4.addresses = [
            {
              address = "192.168.1.99";
              prefixLength = 24;
            }
          ];
        };

        boot = {
          kernelModules = [
            "tpm_tis"
            "tpm_crb"
          ];
          initrd.availableKernelModules = [
            "virtio_net"
            "virtio_pci"
            "virtio_blk"
            "tpm_tis"
            "tpm_crb"
          ];
        };

        services.openssh = {
          enable = true;
          settings = {
            PermitRootLogin = "prohibit-password";
            PasswordAuthentication = false;
            KexAlgorithms = [
              "mlkem768x25519-sha256"
              "sntrup761x25519-sha512"
              "sntrup761x25519-sha512@openssh.com"
            ];
            Ciphers = [
              "aes256-gcm@openssh.com"
              "chacha20-poly1305@openssh.com"
            ];
          };
        };

        users.users.root.openssh.authorizedKeys.keys = [
          (builtins.readFile "${testSshKey}/id_ed25519.pub")
        ];

        nix.settings = {
          substituters = lib.mkForce [ ];
          experimental-features = [
            "nix-command"
            "flakes"
          ];
        };

        environment.systemPackages = with pkgs; [
          cryptsetup
          nixos-facter
          systemd
        ];

        system.stateVersion = lib.trivial.release;
      })
    ];
  };

  kexecTarball = pkgs.runCommand "bootstrap-test-kexec-tarball.tar.gz" { } ''
    mkdir -p work/kexec
    cp ${kexecSystem.config.system.build.kernel}/bzImage work/kexec/bzImage
    cp ${kexecSystem.config.system.build.netbootRamdisk}/initrd work/kexec/initrd
    printf '%s\n' '${kexecSystem.config.system.build.toplevel}/init' > work/kexec/init
    cat > work/kexec/run <<'EOF'
    #!/usr/bin/env bash
    set -euo pipefail
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
    INIT="$(cat "$SCRIPT_DIR/init")"
    KEXEC_EXTRA_FLAGS=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --kexec-extra-flags)
          shift
          if [ -n "''${1:-}" ]; then
            # shellcheck disable=SC2206
            KEXEC_EXTRA_FLAGS+=($1)
          fi
          shift
          ;;
        *) shift ;;
      esac
    done
    KEXEC_BIN="$(command -v kexec)"
    "$KEXEC_BIN" --load "$SCRIPT_DIR/bzImage" \
      --initrd="$SCRIPT_DIR/initrd" \
      --command-line="init=$INIT console=ttyS0 net.ifnames=0 loglevel=4" \
      "''${KEXEC_EXTRA_FLAGS[@]}"
    echo "machine will boot into nixos in 2s..."
    setsid sh -c "sleep 2 && '$KEXEC_BIN' -e" >/dev/null 2>&1 </dev/null &
    EOF
    chmod +x work/kexec/run
    tar -czf "$out" -C work kexec
  '';

  # Shared Python helper verifying the complete multi-boot lifecycle on `target`:
  #   Boot 1: Lanzaboote autoGenerateKeys + autoEnrollKeys + autoReboot
  #   Boot 2: Secure Boot active + pcrlock + staged host key + baseline-enroll-tpm
  #   Boot 3: Cold reboot unlocked ONLY via TPM2 + PIN
  #   Boot 4: Simulated TPM/hardware loss -> unlocked via standalone backup key/password
  verifyTargetBootScript = ''
    def verify_target_lifecycle(
      target_disk: str,
      tmp_dir: str,
      bootstrap_pass: str,
      tpm_pin: str,
      backup_secret: str,
      wipe_password: bool,
      swtpm_dir: str | None = None,
    ) -> None:
      os.environ["NIX_DISK_IMAGE"] = target_disk
      os.environ["NIX_SWTPM_DIR"] = swtpm_dir or os.path.join(tmp_dir, "swtpm-primary")

      with subtest("Boot 1: Target boots unsigned Lanzaboote UKI, generates keys, stages auto-enroll, and auto-reboots"):
        target.start(allow_reboot=True)
        target.wait_for_console_text(r"Please enter (passphrase|recovery key)|Starting password query on /dev/ttyS0")
        target.send_console(f"{bootstrap_pass}\n")
        # Consume Boot 1's backdoor connection before auto-reboot disconnects it
        target.connect()

        # prepare-sb-auto-enroll.service generates keys, writes {PK,KEK,db}.auth,
        # re-signs the ESP, and triggers SuccessAction=reboot.
        # Wait for Boot 2's kernel to enter initrd so all Boot 1 console lines
        # are drained before waiting on Boot 2's LUKS prompt.
        target.wait_for_console_text("Run /init as init process")
        target.wait_for_console_text(r"Please enter (passphrase|recovery key)|Starting password query on /dev/ttyS0")
        target.send_console(f"{bootstrap_pass}\n")
        target.connected = False
        target.connect()
        target.wait_for_unit("multi-user.target")

      with subtest("Boot 2: Verify Secure Boot active, staged host key, pcrlock policy, and enroll TPM2 + PIN"):
        bootctl_status = target.succeed("bootctl status")
        print(bootctl_status)
        assert "Secure Boot: enabled (user)" in bootctl_status, f"Secure Boot not enabled:\n{bootctl_status}"

        sbctl_verify = target.succeed("sbctl verify")
        print(sbctl_verify)

        # Verify staged PQ host age identity arrived with 600 perms and strict PQ agenix decrypted the real host secret!
        staged_mode = target.succeed("stat -c '%a' /etc/agenix/target.agekey").strip()
        assert staged_mode == "600", f"Expected 600 permissions on staged host key, got: {staged_mode}"
        decrypted_secret = target.succeed("cat /run/agenix/bootstrap-check").strip()
        assert decrypted_secret == "bootstrap-agenix-works", f"Unexpected agenix secret: {decrypted_secret!r}"

        target.wait_for_unit("systemd-pcrlock-make-policy.service")
        target.succeed(
          f"printf '%s' '{bootstrap_pass}' > /tmp/unlock.key && chmod 600 /tmp/unlock.key && "
          f"printf '%s' '{tpm_pin}' > /tmp/pin.txt && chmod 600 /tmp/pin.txt"
        )
        wipe_flag = "--wipe-password" if wipe_password else ""
        target.succeed(
          f"baseline-enroll-tpm --unlock-key-file /tmp/unlock.key --tpm-pin-file /tmp/pin.txt {wipe_flag}"
        )
        target.succeed("rm -f /tmp/unlock.key /tmp/pin.txt")

        luks_meta = json.loads(
          target.succeed("cryptsetup luksDump /dev/disk/by-partlabel/disk-main-luks --dump-json-metadata")
        )
        tokens = list(luks_meta.get("tokens", {}).values())
        token_types = {t.get("type") for t in tokens}
        assert "systemd-tpm2" in token_types, f"Missing systemd-tpm2 token: {tokens}"
        tpm2_token = next(t for t in tokens if t.get("type") == "systemd-tpm2")
        assert tpm2_token.get("tpm2-pin") is True, f"TPM2 PIN not enabled: {tpm2_token}"
        assert tpm2_token.get("tpm2_pcrlock") is True, f"TPM2 pcrlock not enabled: {tpm2_token}"

        if wipe_password:
          assert "systemd-recovery" in token_types, f"Missing systemd-recovery token: {tokens}"
          assert len(luks_meta.get("keyslots", {})) == 2, f"Bootstrap password slot not wiped: {luks_meta.get('keyslots')}"
        else:
          # Custom backup password mode keeps password keyslot + adds TPM2+PIN slot
          assert len(luks_meta.get("keyslots", {})) == 2, f"Expected 2 keyslots (backup password + TPM2): {luks_meta.get('keyslots')}"

      with subtest("Boot 3: Cold reboot unlocks root using ONLY TPM2 + PIN under Secure Boot"):
        target.shutdown()
        target.start()
        target.wait_for_console_text(r"Please enter LUKS2 token PIN|Please enter TPM2 PIN|Starting password query on /dev/ttyS0")
        target.send_console(f"{tpm_pin}\n")
        target.wait_for_unit("multi-user.target")

        bootctl_status = target.succeed("bootctl status")
        assert "Secure Boot: enabled (user)" in bootctl_status
        mounts = target.succeed("findmnt -n -o SOURCE,FSTYPE /")
        assert "/dev/mapper/cryptroot" in mounts and "btrfs" in mounts, f"Unexpected root mount: {mounts}"

      with subtest("Boot 4: Simulated TPM/hardware loss unlocks root via standalone offline backup key"):
        target.shutdown()
        # Switch to a fresh, empty swtpm state directory to simulate dead TPM / motherboard swap
        os.environ["NIX_SWTPM_DIR"] = os.path.join(tmp_dir, "swtpm-dead-tpm")
        target.start()
        # Under systemd 262 + crypttab tpm2-device=auto, libcryptsetup's token handler
        # prompts for the LUKS2 token PIN first, then systemd-cryptsetup's TPM2 handler
        # prompts once more before failing against the blank TPM and falling back to
        # the standalone offline backup key / password prompt.
        # Match either the prompt prefix or the ttyS0 agent log line so concurrent
        # kernel printk output splitting a log line never stalls the driver.
        target.wait_for_console_text(r"Please enter LUKS2 token PIN|Starting password query on /dev/ttyS0")
        target.send_console(f"{tpm_pin}\n")
        target.wait_for_console_text("TPM key integrity check failed")
        target.wait_for_console_text(r"Please enter TPM2 PIN|Starting password query on /dev/ttyS0")
        target.send_console(f"{tpm_pin}\n")
        target.wait_for_console_text("TPM key integrity check failed")
        target.wait_for_console_text(r"Please enter (passphrase|recovery key)|Starting password query on /dev/ttyS0")
        target.send_console(f"{backup_secret}\n")
        target.wait_for_unit("multi-user.target")

        mounts = target.succeed("findmnt -n -o SOURCE,FSTYPE /")
        assert "/dev/mapper/cryptroot" in mounts and "btrfs" in mounts, f"Unexpected root mount on recovery boot: {mounts}"
  '';
  fixturesDir = ./fixtures;
in
{
  inherit
    fixturesDir
    installerDiskoScript
    kexecTarball
    mkTargetNode
    testSshKey
    verifyTargetBootScript
    ;
}
