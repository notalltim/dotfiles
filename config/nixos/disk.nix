{ config, lib, ... }:
let
  inherit (lib)
    mkDefault
    mkEnableOption
    mkIf
    mkOption
    optional
    ;
  inherit (lib.types) nullOr str;
  cfg = config.baseline.disk;
  impCfg = config.baseline.impermanence or { enable = false; };
  impEnabled = impCfg.enable or false;
  ephemeralHome = impCfg.ephemeralHome or false;
  persistPath = impCfg.persistPath or "/persist";

  detectedDisks = config.baseline.facter.internalDisks or [ ];
  missingDeviceMessage =
    if !(config.hardware.facter.enable or false) then
      "baseline.disk.device must be set when baseline.disk.enable is true (or enable hardware.facter for single-disk auto-detection)."
    else if detectedDisks == [ ] then
      "baseline.disk.device could not be auto-detected from hardware.facter (no internal disks found). Set baseline.disk.device explicitly."
    else
      "baseline.disk.device is ambiguous: hardware.facter found ${toString (builtins.length detectedDisks)} internal disks (${lib.concatStringsSep ", " detectedDisks}). Set baseline.disk.device explicitly.";

  # Fast NVMe-friendly Btrfs mount options:
  # - compress=zstd:1: ~2x faster writes than default zstd:3 with ~95% of the ratio
  # - noatime: avoids write amplification on reads
  # - discard=async: non-blocking batched SSD TRIM (pairs with LUKS allowDiscards)
  # - space_cache=v2: modern free-space tree cache
  btrfsMountOptions = [
    "compress=zstd:1"
    "noatime"
    "discard=async"
    "space_cache=v2"
  ];
in
{
  options.baseline.disk = {
    enable = mkEnableOption "Declarative disko + LUKS2 full-disk encryption layout";

    device = mkOption {
      type = nullOr str;
      default = null;
      description = ''
        Target block device path (for example `/dev/nvme0n1`, `/dev/vda`,
        or `/dev/disk/by-id/...`). Automatically populated from
        `hardware.facter` when a single internal disk is detected.
      '';
    };

    espSize = mkOption {
      type = str;
      default = "1G";
      description = "Size of the FAT32 EFI System Partition mounted at /boot.";
    };

    swapSize = mkOption {
      type = nullOr str;
      default = null;
      description = ''
        Optional Btrfs swapfile size (for example `"16G"`). Leave null to omit swap.
      '';
    };

    imageSize = mkOption {
      type = nullOr str;
      default = null;
      description = ''
        Optional disko image size for VM builds (for example `"10G"`).
      '';
    };

    luksName = mkOption {
      type = str;
      default = "cryptroot";
      description = "Name of the dm-crypt LUKS2 mapping.";
    };

    luksPasswordFile = mkOption {
      type = str;
      default = "/tmp/disko-luks.key";
      description = ''
        Path to the ephemeral bootstrap passphrase file used by disko during
        initial formatting. This path is only read during partitioning and is
        not persisted into stage-1 crypttab.
      '';
    };

    tpm2 = {
      enable = mkEnableOption "TPM2 LUKS2 unlock in stage 1" // {
        default = true;
      };

      withPin = mkEnableOption "Require a TPM2 PIN when enrolling LUKS2 unlock" // {
        default = true;
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.device != null;
        message = missingDeviceMessage;
      }
    ];

    boot.loader.efi = {
      canTouchEfiVariables = mkDefault true;
      efiSysMountPoint = "/boot";
    };

    boot.initrd = {
      availableKernelModules = lib.optionals cfg.tpm2.enable [
        "tpm_tis"
        "tpm_crb"
      ];
      systemd.tpm2.enable = mkIf cfg.tpm2.enable true;
    };

    security.tpm2 = mkIf cfg.tpm2.enable {
      enable = true;
      tctiEnvironment.enable = mkDefault true;
    };

    # Monthly background checksum verification for Btrfs data & metadata
    services.btrfs.autoScrub = {
      enable = mkDefault true;
      interval = mkDefault "monthly";
      fileSystems = mkDefault [ "/" ];
    };

    disko.devices.disk.main = {
      type = "disk";
      device = if cfg.device != null then cfg.device else throw missingDeviceMessage;
      imageSize = mkIf (cfg.imageSize != null) cfg.imageSize;
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            priority = 1;
            name = "ESP";
            size = cfg.espSize;
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          luks = {
            size = "100%";
            content = {
              type = "luks";
              name = cfg.luksName;
              passwordFile = cfg.luksPasswordFile;
              extraFormatArgs = [
                "--type=luks2"
                # AES-256-XTS (512-bit XTS key = two 256-bit AES keys -> 128-bit PQ strength)
                "--cipher=aes-xts-plain64"
                "--key-size=512"
                "--hash=sha512"
                "--pbkdf=argon2id"
                "--sector-size=4096"
              ];
              settings = {
                allowDiscards = true;
                # Bypass dm-crypt read/write workqueues for higher NVMe parallel IOPS
                bypassWorkqueues = mkDefault true;
                crypttabExtraOpts = optional cfg.tpm2.enable "tpm2-device=auto";
              };
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ];
                postCreateHook = mkIf impEnabled ''
                  MNT=$(mktemp -d)
                  mount -o subvol=/ /dev/mapper/${lib.escapeShellArg cfg.luksName} "$MNT"
                  trap 'umount "$MNT" || true; rmdir "$MNT" || true' EXIT
                  if [ ! -e "$MNT/@root-blank" ]; then
                    btrfs subvolume snapshot -r "$MNT/@root" "$MNT/@root-blank"
                  fi
                '';
                subvolumes = {
                  "@root" = {
                    mountpoint = "/";
                    mountOptions = btrfsMountOptions;
                  };
                  "@nix" = {
                    mountpoint = "/nix";
                    mountOptions = btrfsMountOptions;
                  };
                  "@persist" = mkIf impEnabled {
                    mountpoint = persistPath;
                    mountOptions = btrfsMountOptions;
                  };
                  "@log" = mkIf impEnabled {
                    mountpoint = "/var/log";
                    mountOptions = btrfsMountOptions;
                  };
                  "@home" = mkIf (impEnabled && !ephemeralHome) {
                    mountpoint = "/home";
                    mountOptions = btrfsMountOptions;
                  };
                  "@swap" = mkIf (cfg.swapSize != null) {
                    mountpoint = "/.swapvol";
                    mountOptions = [ "noatime" ];
                    swap.swapfile.size = cfg.swapSize;
                  };
                };
              };
            };
          };
        };
      };
    };
  };
}
