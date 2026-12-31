# Model- and chipset-specific hardware quirks matched from SMBIOS and PCI
# metadata in facter.json. Keep only true board/firmware/chipset errata here;
# generic GPU, CPU, disk, laptop, and bus behavior belongs in the other
# config/nixos/facter/ modules.
{
  config,
  lib,
  options,
  ...
}:
let
  inherit (lib)
    any
    elem
    hasInfix
    mkDefault
    mkIf
    mkMerge
    mkOverride
    optionalAttrs
    toLower
    ;

  report = config.hardware.facter.report;
  smbios = report.smbios or { };
  sysManufacturer = smbios.system.manufacturer or "";
  sysProduct = smbios.system.product or "";
  boardProduct = smbios.board.product or "";
  networkControllers = report.hardware.network_controller or [ ];

  isDellXps15_9570 = sysManufacturer == "Dell Inc." && sysProduct == "XPS 15 9570";
  isMsiMs7d77 = hasInfix "MS-7D77" boardProduct;

  mt7921eDeviceHexIds = [
    "0608" # MT7921K / RZ608
    "0616" # MT7922 / RZ616
    "7920" # MT7920
    "7922" # MT7922
    "7961" # MT7921
  ];

  hasMt7921e = any (
    d:
    let
      vendor = toLower (d.vendor.hex or "");
      device = toLower (d.device.hex or "");
    in
    (d.driver or "") == "mt7921e"
    || (d.driver_module or "") == "mt7921e"
    || (vendor == "14c3" && elem device mt7921eDeviceHexIds)
    || (vendor == "0b48" && device == "7922")
  ) networkControllers;
in
{
  config = mkIf config.hardware.facter.enable (mkMerge [
    # Dell XPS 15 9570:
    # - acpi_rev_override avoids rcu_sched freezes on resume/dGPU power transitions
    # - mem_sleep_default=deep uses S3 deep sleep instead of power-hungry s2idle
    # - TPM 2.0 lacks TPM2_CC_PolicyAuthorizeNV required by systemd-pcrlock
    (mkIf isDellXps15_9570 (mkMerge [
      {
        boot.kernelParams = [
          "acpi_rev_override"
          "mem_sleep_default=deep"
        ];
      }
      (optionalAttrs (options.boot ? lanzaboote) {
        boot.lanzaboote.measuredBoot.enable = mkOverride 900 false;
      })
    ]))

    # MSI PRO B650M-A WIFI (MS-7D77): Nuvoton NCT6687D Super I/O fan/sensor driver
    (mkIf isMsiMs7d77 {
      boot.kernelModules = [ "nct6687d" ];
      boot.extraModulePackages = [ config.boot.kernelPackages.nct6687d ];
    })

    # MediaTek MT7921/MT7922 (mt7921e): disable PCIe ASPM and Wi-Fi power saving
    # to avoid runtime-PM WPDMA resets (mt792x_pm_wake_work -> mt76_dma_rx_cleanup)
    # triggering IOMMU DMA unmap warnings and page_pool list corruption panics.
    (mkIf hasMt7921e {
      boot.extraModprobeConfig = ''
        options mt7921e disable_aspm=1
      '';
      networking.networkmanager.wifi.powersave = mkDefault false;
    })
  ]);
}
