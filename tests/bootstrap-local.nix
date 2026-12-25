{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  testLib = import ./_lib.nix { inherit inputs pkgs; };
in
pkgs.testers.runNixOSTest {
  name = "bootstrap-local";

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

      BOOTSTRAP_PASS = "bootstrap-local-ephemeral"
      TPM_PIN = "123456"

      tmp_dir = tempfile.mkdtemp(prefix="bootstrap-local-")
      target_disk = os.path.join(tmp_dir, "target.qcow2")
      shared_swtpm = os.path.join(tmp_dir, "swtpm-shared")

      subprocess.run(
        ["${qemuImg}", "create", "-f", "qcow2", target_disk, "8G"],
        check=True,
      )

      with subtest("Mode A (USB --local): Run real bootstrap CLI to partition, stage host key, enroll recovery key, and install NixOS"):
        # Share the exact same swtpm state directory between installer and target
        # (matching real physical hardware) so clearing the installer's premature
        # pcrlock TPM NV index is genuinely tested across install -> Boot 1.
        os.environ["NIX_SWTPM_DIR"] = shared_swtpm
        os.environ["QEMU_OPTS"] = f"-drive file={target_disk},if=virtio,cache=writeback,werror=report,format=qcow2"
        installer.start()
        installer.wait_for_unit("multi-user.target")

        installer.succeed("test -b /dev/vdb")
        installer.succeed(f"printf '%s' '{BOOTSTRAP_PASS}' > /tmp/bootstrap.pass && chmod 600 /tmp/bootstrap.pass")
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
          "--bootstrap-password-file /tmp/bootstrap.pass "
          "--recovery-key-out /tmp/recovery.key "
          "--skip-secrets "
          "--no-reboot "
          "--yes "
          "target"
        )

        # Verify ephemeral /tmp/disko-luks.key was cleaned up by bootstrap
        installer.succeed("test ! -e /tmp/disko-luks.key")

        recovery_key = installer.succeed("cat /tmp/recovery.key").strip()
        assert len(recovery_key) >= 32, f"Expected valid recovery key, got: {recovery_key!r}"

        installer.succeed("umount -R /mnt && cryptsetup close cryptroot && sync")
        installer.shutdown()
        os.environ.pop("QEMU_OPTS", None)

      verify_target_lifecycle(
        target_disk=target_disk,
        tmp_dir=tmp_dir,
        bootstrap_pass=BOOTSTRAP_PASS,
        tpm_pin=TPM_PIN,
        backup_secret=recovery_key,
        wipe_password=True,
        swtpm_dir=shared_swtpm,
      )
    '';
}
