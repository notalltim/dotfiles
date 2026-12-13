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
  detectedDisks = config.baseline.facter.internalDisks or [ ];
  missingDeviceMessage =
    if !(config.hardware.facter.enable or false) then
      "baseline.disk.device must be set when baseline.disk.enable is true (or enable hardware.facter for single-disk auto-detection)."
    else if detectedDisks == [ ] then
      "baseline.disk.device could not be auto-detected from hardware.facter (no internal disks found). Set baseline.disk.device explicitly."
    else
      "baseline.disk.device is ambiguous: hardware.facter found ${toString (builtins.length detectedDisks)} internal disks (${lib.concatStringsSep ", " detectedDisks}). Set baseline.disk.device explicitly.";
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
                "--pbkdf=argon2id"
              ];
              settings = {
                allowDiscards = true;
                crypttabExtraOpts = optional cfg.tpm2.enable "tpm2-device=auto";
              };
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ];
                subvolumes = {
                  "@root" = {
                    mountpoint = "/";
                    mountOptions = [
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  "@nix" = {
                    mountpoint = "/nix";
                    mountOptions = [
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  "@swap" = mkIf (cfg.swapSize != null) {
                    mountpoint = "/.swapvol";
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
