{ config, lib, ... }:
let
  inherit (lib)
    any
    filter
    hasPrefix
    mkDefault
    mkIf
    mkMerge
    mkOption
    optional
    ;
  inherit (lib.types) listOf str;

  disks = config.hardware.facter.report.hardware.disk or [ ];
  hasNVMe = any (x: (x.driver or null) == "nvme") disks;

  diskNames =
    d:
    (d.unix_device_names or [ ]) ++ optional ((d.unix_device_name or null) != null) d.unix_device_name;

  isRemovableOrVirtual =
    d:
    let
      driver = d.driver or null;
      hotplug = d.hotplug or null;
      busName = (d.bus_type or { }).name or null;
      names = diskNames d;
    in
    driver == "usb-storage"
    || driver == "uas"
    || hotplug == "usb"
    || hotplug == "pcmcia"
    || hotplug == "cardbus"
    || busName == "USB"
    || any (
      p:
      hasPrefix "/dev/disk/by-id/usb-" p
      || hasPrefix "/dev/sr" p
      || hasPrefix "/dev/loop" p
      || hasPrefix "/dev/zram" p
    ) names;

  pickPreferredPath =
    names:
    let
      byId = filter (hasPrefix "/dev/disk/by-id/") names;
      byPath = filter (hasPrefix "/dev/disk/by-path/") names;
    in
    if byId != [ ] then
      builtins.head byId
    else if byPath != [ ] then
      builtins.head byPath
    else
      builtins.head names;

  internalDisks = map (d: pickPreferredPath (diskNames d)) (
    filter (d: diskNames d != [ ] && !isRemovableOrVirtual d) disks
  );
in
{
  options.baseline.facter.internalDisks = mkOption {
    type = listOf str;
    default = if config.hardware.facter.enable then internalDisks else [ ];
    readOnly = true;
    internal = true;
    description = ''
      Non-USB internal block devices detected from hardware.facter.report,
      preferring stable /dev/disk/by-id paths when available.
    '';
  };

  config = mkIf config.hardware.facter.enable (mkMerge [
    (mkIf config.hardware.facter.detected.graphics.amd.enable {
      hardware.amdgpu.initrd.enable = mkDefault true;
    })
    (mkIf hasNVMe { services.fstrim.enable = mkDefault true; })
    (mkIf (builtins.length internalDisks == 1) {
      baseline.disk.device = mkDefault (builtins.head internalDisks);
    })
  ]);
}
