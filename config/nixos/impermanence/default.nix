{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkDefault
    mkEnableOption
    mkIf
    mkOption
    ;
  inherit (lib.types)
    anything
    int
    listOf
    str
    ;
  cfg = config.baseline.impermanence;
  diskCfg = config.baseline.disk;
in
{
  imports = [ ./paths.nix ];

  options.baseline.impermanence = {
    enable = mkEnableOption "Btrfs root rollback + nix-community/impermanence";

    persistPath = mkOption {
      type = str;
      default = "/persist";
      description = "Mountpoint of the persistent Btrfs subvolume.";
    };

    ephemeralHome = mkEnableOption ''
      Reset /home along with / on every boot (omits the persistent @home Btrfs
      subvolume; persist desired user directories via environment.persistence)
    '';

    keepOldRootsDays = mkOption {
      type = int;
      default = 14;
      description = ''
        Days to retain previous @root snapshots under @old_roots/ on the
        top-level Btrfs filesystem before pruning. Set to 0 to delete
        immediately on every boot.
      '';
    };

    directories = mkOption {
      type = listOf anything;
      default = [ ];
      description = ''
        System directories to persist under persistPath. Reactive defaults are
        declared in ./paths.nix; hosts or feature modules can also append
        entries here.
      '';
    };

    files = mkOption {
      type = listOf anything;
      default = [ ];
      description = ''
        System files to persist under persistPath. Reactive defaults are
        declared in ./paths.nix; hosts or feature modules can also append
        entries here.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = diskCfg.enable;
        message = "baseline.impermanence.enable requires baseline.disk.enable = true (Btrfs layout with @root/@persist/@log).";
      }
    ];

    # Mount /persist and /var/log in stage-1 initrd so agenix (host identity
    # under /persist/etc/ssh), hashedPasswordFile, impermanence mounts, and
    # early journald are available immediately at boot.
    fileSystems = {
      ${cfg.persistPath}.neededForBoot = true;
      "/var/log".neededForBoot = true;
    };

    # Required by impermanence for user-level bind mounts when ephemeralHome is enabled.
    programs.fuse.userAllowOther = mkIf cfg.ephemeralHome (mkDefault true);

    # Roll back @root to the pristine @root-blank snapshot in stage-1 initrd
    # right after LUKS unlock and before sysroot.mount mounts /.
    boot.initrd.systemd.services.btrfs-rollback = {
      description = "Rollback Btrfs @root subvolume to pristine @root-blank snapshot";
      wantedBy = [ "initrd.target" ];
      after = [ "systemd-cryptsetup@${diskCfg.luksName}.service" ];
      before = [ "sysroot.mount" ];
      unitConfig.DefaultDependencies = "no";
      serviceConfig.Type = "oneshot";
      path = with pkgs; [
        btrfs-progs
        coreutils
        findutils
        util-linux
      ];
      script = ''
        set -euo pipefail
        mkdir -p /btrfs_tmp
        mount -o subvol=/ /dev/mapper/${lib.escapeShellArg diskCfg.luksName} /btrfs_tmp
        trap 'umount /btrfs_tmp || true' EXIT

        delete_subvolume_recursively() {
          local subvol="$1"
          local nested
          while IFS= read -r nested; do
            [ -n "$nested" ] || continue
            delete_subvolume_recursively "/btrfs_tmp/$nested"
          done < <(btrfs subvolume list -o "$subvol" | cut -f 9- -d ' ')
          btrfs subvolume delete "$subvol"
        }

        # Auto-create a pristine read-only @root-blank if migrating in-place
        if [ ! -e /btrfs_tmp/@root-blank ]; then
          btrfs subvolume create /btrfs_tmp/@root-blank
          btrfs property set -ts /btrfs_tmp/@root-blank ro true
        fi

        if [ -e /btrfs_tmp/@root ]; then
          if [ "${toString cfg.keepOldRootsDays}" -gt 0 ]; then
            mkdir -p /btrfs_tmp/@old_roots
            timestamp="$(date --date="@$(stat -c %Y /btrfs_tmp/@root)" "+%Y-%m-%d_%H:%M:%S")"
            target="/btrfs_tmp/@old_roots/$timestamp"
            suffix=1
            while [ -e "$target" ]; do
              target="/btrfs_tmp/@old_roots/''${timestamp}_''${suffix}"
              suffix=$((suffix + 1))
            done
            mv /btrfs_tmp/@root "$target"

            while IFS= read -r old; do
              [ -n "$old" ] || continue
              delete_subvolume_recursively "$old"
            done < <(find /btrfs_tmp/@old_roots/ -maxdepth 1 -mindepth 1 -mtime +${toString cfg.keepOldRootsDays})
          else
            delete_subvolume_recursively /btrfs_tmp/@root
          fi
        fi

        btrfs subvolume snapshot /btrfs_tmp/@root-blank /btrfs_tmp/@root
      '';
    };

    environment.persistence.${cfg.persistPath} = {
      hideMounts = true;
      inherit (cfg) files directories;
    };
  };
}
