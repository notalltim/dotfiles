{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  testLib = import ./_lib.nix { inherit inputs pkgs; };

  # Build a real bootable ISO image using our exact installer/module.nix,
  # adding only deterministic test networking + the test SSH pubkey so
  # `controller` can SSH directly into the CD-ROM-booted ISO over vlan1.
  testIsoSystem = inputs.nixpkgs.lib.nixosSystem {
    inherit pkgs;
    modules = [
      (import ../installer/module.nix { inherit inputs; })
      {
        networking = {
          networkmanager.enable = lib.mkForce false;
          useDHCP = false;
          firewall.enable = false;
          interfaces.eth1.ipv4.addresses = [
            {
              address = "192.168.1.2";
              prefixLength = 24;
            }
          ];
        };

        boot.kernelParams = [
          "net.ifnames=0"
          "console=ttyS0"
        ];

        users.users.root.openssh.authorizedKeys.keys = [
          (builtins.readFile "${testLib.testSshKey}/id_ed25519.pub")
        ];

        nix.settings.substituters = lib.mkForce [ ];
      }
    ];
  };
  testIsoFile = "${testIsoSystem.config.system.build.isoImage}/iso/${testIsoSystem.config.image.fileName}";
in
pkgs.testers.runNixOSTest {
  name = "installer-iso-boot";

  nodes = {
    target = testLib.mkTargetNode;

    controller = { nodes, pkgs, ... }: {
      networking = {
        useDHCP = false;
        firewall.enable = false;
        interfaces.eth1.ipv4.addresses = [
          {
            address = "192.168.1.1";
            prefixLength = 24;
          }
        ];
      };

      virtualisation = {
        memorySize = 2048;
        cores = 2;
        additionalPaths = [
          nodes.target.system.build.toplevel
          nodes.target.system.build.diskoScript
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
        openssh
      ];

      system.stateVersion = "25.05";
    };

    # Bare UEFI + TPM2 VM with an empty /dev/vda and our real .iso attached as -cdrom
    iso_vm = { pkgs, ... }: {
      fileSystems."/" = {
        device = "nodev";
        fsType = "tmpfs";
      };
      virtualisation = {
        memorySize = 2048;
        cores = 2;
        directBoot.enable = false;
        mountHostNixStore = false;
        useDefaultFilesystems = false;
        fileSystems = lib.mkForce { };
        useEFIBoot = true;
        efi.OVMF = pkgs.OVMFFull;
        tpm.enable = true;
        qemu.options = [
          "-cdrom"
          testIsoFile
        ];
      };
      system.stateVersion = "25.05";
    };
  };

  testScript =
    { nodes, ... }:
    let
      targetToplevel = nodes.target.system.build.toplevel;
      targetDiskoScript = nodes.target.system.build.diskoScript;
      qemuImg = "${nodes.target.virtualisation.qemu.package}/bin/qemu-img";
    in
    ''
      import os
      import subprocess
      import tempfile

      BOOTSTRAP_PASS = "iso-boot-test-pass"

      tmp_dir = tempfile.mkdtemp(prefix="installer-iso-boot-")
      target_disk = os.path.join(tmp_dir, "target.qcow2")

      subprocess.run(
        ["${qemuImg}", "create", "-f", "qcow2", target_disk, "8G"],
        check=True,
      )

      controller.start()
      os.environ["NIX_DISK_IMAGE"] = target_disk
      iso_vm.start(allow_reboot=True)

      controller.wait_for_unit("multi-user.target")
      controller.succeed(
        "cp ${testLib.testSshKey}/id_ed25519 /tmp/ssh.key && chmod 600 /tmp/ssh.key && "
        f"printf '%s' '{BOOTSTRAP_PASS}' > /tmp/bootstrap.pass && chmod 600 /tmp/bootstrap.pass"
      )

      ssh_cmd = (
        "ssh -i /tmp/ssh.key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
        "-o ConnectTimeout=5 root@192.168.1.2"
      )

      with subtest("1. Real .iso CD-ROM boots under UEFI OVMF and exposes PQ-hardened SSH with authorized key"):
        controller.wait_until_succeeds(f"{ssh_cmd} true", timeout=120)
        controller.succeed(f"{ssh_cmd} 'test -d /sys/firmware/efi'")
        controller.succeed(f"{ssh_cmd} \"grep -q 'VARIANT_ID=installer' /etc/os-release\"")
        # Verify ISO sshd enforces PQ-only KEX (negotiates mlkem768x25519-sha256 and rejects classical-only KEX)
        kex_log = controller.succeed(f"{ssh_cmd} -vv true 2>&1")
        assert "kex: algorithm: mlkem768x25519-sha256" in kex_log, f"Expected PQ KEX mlkem768x25519-sha256:\n{kex_log}"
        controller.fail(f"{ssh_cmd} -o KexAlgorithms=curve25519-sha256 true")

      with subtest("2. ISO pre-installs all bootstrap tools, flakes, and YubiKey/TPM2 services"):
        controller.succeed(f"{ssh_cmd} 'systemctl is-active sshd.service pcscd.service'")
        for tool_check in [
          "bootstrap --help >/dev/null",
          "nixos-facter --version >/dev/null",
          "disko --help >/dev/null",
          "sbctl --help >/dev/null",
          "age --version >/dev/null",
          "rage --version >/dev/null",
          "age-plugin-yubikey --version >/dev/null",
          "command -v age-plugin-fido2-hmac >/dev/null",
          "tpm2_getcap properties-fixed >/dev/null",
          "nix show-config | grep -q flakes",
        ]:
          controller.succeed(f"{ssh_cmd} '{tool_check}'")

      with subtest("3. Remote bootstrap against booted .iso succeeds AND built-in remote reboot returns cleanly without hanging"):
        # Note: intentionally OMIT --no-reboot to exercise the built-in detached remote reboot!
        controller.succeed(
          "bootstrap --remote root@192.168.1.2 "
          "--ssh-identity /tmp/ssh.key "
          "--store-paths ${targetDiskoScript} ${targetToplevel} "
          "--disk /dev/vda "
          "--bootstrap-password-file /tmp/bootstrap.pass "
          "--recovery-key-out /tmp/recovery.key "
          "--skip-secrets "
          "--yes "
          "target"
        )

        recovery_key = controller.succeed("cat /tmp/recovery.key").strip()
        assert len(recovery_key) >= 32, f"Expected valid recovery key, got: {recovery_key!r}"

        # Confirm the built-in detached reboot actually rebooted iso_vm directly
        # into the freshly installed encrypted NixOS disk (Lanzaboote UKI -> LUKS prompt).
        iso_vm.wait_for_console_text(r"Please enter (passphrase|recovery key)|Starting password query on /dev/ttyS0")

      iso_vm.crash()
      controller.shutdown()
    '';
}
