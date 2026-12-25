{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  testLib = import ./_lib.nix { inherit inputs pkgs; };
in
pkgs.testers.runNixOSTest {
  name = "bootstrap-remote-nixos";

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
          testLib.kexecTarball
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

    # Normal running NixOS system (NOT an installer ISO) so nixos-anywhere MUST
    # execute kexec to switch into an in-memory installer environment.
    existing_nixos = { pkgs, ... }: {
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

      virtualisation = {
        memorySize = 3072;
        diskSize = 4096;
        cores = 2;
        useEFIBoot = true;
        efi.OVMF = pkgs.OVMFFull;
        tpm.enable = true;
      };

      environment.systemPackages = with pkgs; [ kexec-tools ];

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

      BOOTSTRAP_PASS = "bootstrap-remote-kexec-pass"
      TPM_PIN = "135790"

      tmp_dir = tempfile.mkdtemp(prefix="bootstrap-remote-nixos-")
      target_disk = os.path.join(tmp_dir, "target.qcow2")

      subprocess.run(
        ["${qemuImg}", "create", "-f", "qcow2", target_disk, "8G"],
        check=True,
      )

      with subtest("Mode B2 (Remote -> Existing NixOS via kexec): controller kexecs existing_nixos and installs encrypted NixOS"):
        controller.start()
        os.environ["QEMU_OPTS"] = f"-drive file={target_disk},if=virtio,cache=writeback,werror=report,format=qcow2"
        existing_nixos.start(allow_reboot=True)
        os.environ.pop("QEMU_OPTS", None)

        controller.wait_for_unit("multi-user.target")
        existing_nixos.wait_for_unit("sshd.service")
        existing_nixos.succeed("test -b /dev/vdb")

        # Confirm target is NOT an installer ISO before kexec
        existing_nixos.fail("grep -q 'VARIANT_ID=installer' /etc/os-release")
        boot_id_before = existing_nixos.succeed("cat /proc/sys/kernel/random/boot_id").strip()

        controller.succeed(
          "cp ${testLib.testSshKey}/id_ed25519 /tmp/ssh.key && chmod 600 /tmp/ssh.key && "
          f"printf '%s' '{BOOTSTRAP_PASS}' > /tmp/bootstrap.pass && chmod 600 /tmp/bootstrap.pass && "
          "mkdir -p /tmp/stage/etc/agenix && chmod 700 /tmp/stage/etc/agenix && "
          "AGE_PQC_REQUIRED=YES rage -d -i ${testLib.fixturesDir}/test-master.agekey ${testLib.fixturesDir}/target.age > /tmp/stage/etc/agenix/target.agekey && "
          "chmod 600 /tmp/stage/etc/agenix/target.agekey"
        )

        out = controller.succeed(
          "bootstrap --remote root@192.168.1.2 "
          "--ssh-identity /tmp/ssh.key "
          "--kexec ${testLib.kexecTarball} "
          "--store-paths ${testLib.installerDiskoScript} ${targetToplevel} "
          "--extra-files-dir /tmp/stage "
          "--bootstrap-password-file /tmp/bootstrap.pass "
          "--recovery-key-out /tmp/recovery.key "
          "--skip-secrets "
          "--no-reboot "
          "--yes "
          "target"
        )
        print(out)
        assert "Pinned stable IPv6 link-local target: fe80::" in out, (
          f"Expected bootstrap to pin EUI-64 fe80:: link-local before kexec:\n{out}"
        )

        # Verify kexec actually ran AND changed IPv4 (192.168.1.2 -> 192.168.1.99),
        # proving bootstrap survived the IPv4 change over IPv6 link-local!
        controller.fail(
          "ssh -i /tmp/ssh.key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
          "-o ConnectTimeout=2 root@192.168.1.2 true"
        )
        boot_id_after = controller.succeed(
          "ssh -i /tmp/ssh.key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
          "root@192.168.1.99 cat /proc/sys/kernel/random/boot_id"
        ).strip()
        assert boot_id_before != boot_id_after, "Expected nixos-anywhere to kexec into new kernel!"
        controller.succeed(
          "ssh -i /tmp/ssh.key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
          "root@192.168.1.99 grep -q 'VARIANT_ID=installer' /etc/os-release"
        )

        recovery_key = controller.succeed("cat /tmp/recovery.key").strip()
        assert len(recovery_key) >= 32, f"Expected valid recovery key, got: {recovery_key!r}"

        # Cleanly unmount & close LUKS over SSH, then stop the kexec'd VM before handing disk to target VM
        controller.succeed(
          "ssh -i /tmp/ssh.key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
          "root@192.168.1.99 'umount -R /mnt && cryptsetup close cryptroot && sync'"
        )
        existing_nixos.crash()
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
