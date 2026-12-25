{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  testLib = import ./_lib.nix { inherit inputs pkgs; };
in
pkgs.testers.runNixOSTest {
  name = "bootstrap-backup-password";

  nodes = {
    target = testLib.mkTargetNode;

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
      import json
      import os
      import subprocess
      import tempfile

      ${testLib.verifyTargetBootScript}

      BACKUP_PASSWORD = "correct-horse-offline-vault-passphrase"
      TPM_PIN = "654321"

      tmp_dir = tempfile.mkdtemp(prefix="bootstrap-backup-pass-")
      target_disk = os.path.join(tmp_dir, "target.qcow2")

      subprocess.run(
        ["${qemuImg}", "create", "-f", "qcow2", target_disk, "8G"],
        check=True,
      )

      with subtest("Mode C (--backup-password): Install with custom offline backup password instead of recovery key"):
        os.environ["QEMU_OPTS"] = f"-drive file={target_disk},if=virtio,cache=writeback,werror=report,format=qcow2"
        installer.start()
        installer.wait_for_unit("multi-user.target")

        installer.succeed(f"printf '%s' '{BACKUP_PASSWORD}' > /tmp/backup.pass && chmod 600 /tmp/backup.pass")
        installer.succeed(
          "mkdir -p /tmp/stage/etc/agenix && chmod 700 /tmp/stage/etc/agenix && "
          "AGE_PQC_REQUIRED=YES rage -d -i ${testLib.fixturesDir}/test-master.agekey ${testLib.fixturesDir}/target.age > /tmp/stage/etc/agenix/target.agekey && "
          "chmod 600 /tmp/stage/etc/agenix/target.agekey"
        )

        installer.succeed(
          "bootstrap --local "
          "--store-paths ${testLib.installerDiskoScript} ${targetToplevel} "
          "--disk /dev/vdb "
          "--extra-files-dir /tmp/stage "
          "--backup-password "
          "--bootstrap-password-file /tmp/backup.pass "
          "--skip-secrets "
          "--no-reboot "
          "--yes "
          "target"
        )

        installer.succeed("umount -R /mnt && cryptsetup close cryptroot && sync")
        installer.shutdown()
        os.environ.pop("QEMU_OPTS", None)

      verify_target_lifecycle(
        target_disk=target_disk,
        tmp_dir=tmp_dir,
        bootstrap_pass=BACKUP_PASSWORD,
        tpm_pin=TPM_PIN,
        backup_secret=BACKUP_PASSWORD,
        wipe_password=False,
      )
    '';
}
