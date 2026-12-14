{ config, lib, ... }:
let
  inherit (lib)
    any
    elem
    hasInfix
    mkDefault
    mkIf
    mkMerge
    mkOption
    toLower
    ;
  inherit (lib.types) bool;

  report = config.hardware.facter.report;
  chassisList = report.smbios.chassis or [ ];
  cpus = report.hardware.cpu or [ ];

  laptopChassisTypes = [
    "Notebook"
    "Laptop"
    "Portable"
    "Sub Notebook"
    "Convertible"
    "Detachable"
  ];

  isLaptop = any (c: elem (c.chassis_type.name or "") laptopChassisTypes) chassisList;
  hasIntelCpu = any (c: (c.vendor_name or "") == "GenuineIntel") cpus;

  hasThunderbolt = any (
    d: (d.driver or "") == "thunderbolt" || (d.driver_module or "") == "thunderbolt"
  ) ((report.hardware.pci or [ ]) ++ (report.hardware.bridge or [ ]));

  qmkVendorHexIds = [
    "3434" # Keychron
    "3297" # ZSA
    "feed" # QMK default VID
  ];

  hasQmkKeyboard = any (
    d:
    let
      vendor = toLower (d.vendor.hex or "");
      model = toLower (d.model or "");
    in
    elem vendor qmkVendorHexIds || hasInfix "keychron" model || hasInfix "qmk" model
  ) ((report.hardware.keyboard or [ ]) ++ (report.hardware.usb or [ ]));
in
{
  options.baseline.facter.isLaptop = mkOption {
    type = bool;
    default = if config.hardware.facter.enable then isLaptop else false;
    readOnly = true;
    internal = true;
    description = "Whether SMBIOS chassis metadata indicates a laptop/portable form factor.";
  };

  config = mkIf config.hardware.facter.enable (mkMerge [
    # Laptop defaults derived from SMBIOS chassis type
    (mkIf isLaptop {
      services = {
        libinput.enable = mkDefault true;
        automatic-timezoned.enable = mkDefault true;
        tlp.enable = mkDefault (
          !config.services.power-profiles-daemon.enable && !config.services.tuned.enable
        );
        thermald.enable = mkIf hasIntelCpu (mkDefault true);
      };
    })

    # Thunderbolt authorization daemon
    (mkIf hasThunderbolt { services.hardware.bolt.enable = mkDefault true; })

    # QMK / VIA keyboard udev rules
    (mkIf hasQmkKeyboard { hardware.keyboard.qmk.enable = mkDefault true; })
  ]);
}
