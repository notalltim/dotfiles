{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  testLib = import ./_lib.nix { inherit inputs pkgs; };
in
pkgs.testers.runNixOSTest {
  name = "bootstrap-remote-usb";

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
          testLib.installerDiskoScript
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
        rage
      ];

      system.stateVersion = "25.05";
    };

    # Mirrors our custom USB installer ISO (VARIANT_ID=installer + SSH authorized key)
    usb_target = { pkgs, ... }: {
      system.nixos.variant_id = "installer";

      networking = {
        useDHCP = false;
        firewall.enable = false;
        interfaces.eth1.ipv4.addresses = [
          {
            address = "192.168.1.2";
            prefixLength = 24;
          }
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
        (builtins.readFile "${testLib.testSshKey}/id_ed25519.pub")
      ];

      nix.settings = {
        substituters = lib.mkForce [ ];
        experimental-features = [
          "nix-command"
          "flakes"
        ];
      };

      virtualisation = {
        memorySize = 2048;
        cores = 2;
        useEFIBoot = true;
        efi.OVMF = pkgs.OVMFFull;
        tpm.enable = true;
      };

      environment.systemPackages = with pkgs; [
        cryptsetup
        nixos-facter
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
      import json
      import os
      import subprocess
      import tempfile

      ${testLib.verifyTargetBootScript}

      BOOTSTRAP_PASS = "bootstrap-remote-usb-pass"
      TPM_PIN = "246810"

      tmp_dir = tempfile.mkdtemp(prefix="bootstrap-remote-usb-")
      target_disk = os.path.join(tmp_dir, "target.qcow2")

      subprocess.run(
        ["${qemuImg}", "create", "-f", "qcow2", target_disk, "8G"],
        check=True,
      )

      with subtest("Mode B1 (Remote -> Booted USB ISO): controller provisions usb_target over SSH via nixos-anywhere (skips kexec)"):
        controller.start()
        os.environ["QEMU_OPTS"] = f"-drive file={target_disk},if=virtio,cache=writeback,werror=report,format=qcow2"
        usb_target.start()
        os.environ.pop("QEMU_OPTS", None)

        controller.wait_for_unit("multi-user.target")
        usb_target.wait_for_unit("sshd.service")
        usb_target.succeed("test -b /dev/vdb")

        controller.succeed(
          "cp ${testLib.testSshKey}/id_ed25519 /tmp/ssh.key && chmod 600 /tmp/ssh.key && "
          f"printf '%s' '{BOOTSTRAP_PASS}' > /tmp/bootstrap.pass && chmod 600 /tmp/bootstrap.pass && "
          "mkdir -p /tmp/stage/etc/agenix && chmod 700 /tmp/stage/etc/agenix && "
          "AGE_PQC_REQUIRED=YES rage -d -i ${testLib.fixturesDir}/test-master.agekey ${testLib.fixturesDir}/target.age > /tmp/stage/etc/agenix/target.agekey && "
          "chmod 600 /tmp/stage/etc/agenix/target.agekey"
        )

        # Verify VARIANT_ID=installer is present so nixos-anywhere skips kexec
        usb_target.succeed("grep -q 'VARIANT_ID=installer' /etc/os-release")
        boot_id_before = usb_target.succeed("cat /proc/sys/kernel/random/boot_id").strip()

        controller.succeed(
          "bootstrap --remote root@192.168.1.2 "
          "--ssh-identity /tmp/ssh.key "
          "--store-paths ${testLib.installerDiskoScript} ${targetToplevel} "
          "--extra-files-dir /tmp/stage "
          "--bootstrap-password-file /tmp/bootstrap.pass "
          "--recovery-key-out /tmp/recovery.key "
          "--skip-secrets "
          "--no-reboot "
          "--yes "
          "target"
        )

        # Confirm kexec was skipped (same boot_id on usb_target)
        boot_id_after = usb_target.succeed("cat /proc/sys/kernel/random/boot_id").strip()
        assert boot_id_before == boot_id_after, "Expected nixos-anywhere to skip kexec on installer ISO!"

        recovery_key = controller.succeed("cat /tmp/recovery.key").strip()
        assert len(recovery_key) >= 32, f"Expected valid recovery key, got: {recovery_key!r}"

        usb_target.succeed("umount -R /mnt && cryptsetup close cryptroot && sync")
        usb_target.shutdown()
        controller.shutdown()

      verify_target_lifecycle(
        target_disk=target_disk,
        tmp_dir=tmp_dir,
        bootstrap_pass=BOOTSTRAP_PASS,
        tpm_pin=TPM_PIN,
        backup_secret=recovery_key,
        wipe_password=True,
      )
    '';
}
