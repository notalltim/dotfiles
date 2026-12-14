# Model-specific hardware quirks matched from SMBIOS metadata in facter.json.
# Keep only true board/firmware errata here; generic GPU, CPU, disk, laptop,
# and bus behavior belongs in the other config/nixos/facter/ modules.
{
  config,
  lib,
  options,
  ...
}:
let
  inherit (lib)
    hasInfix
    mkIf
    mkMerge
    mkOverride
    optionalAttrs
    ;

  smbios = config.hardware.facter.report.smbios or { };
  sysManufacturer = smbios.system.manufacturer or "";
  sysProduct = smbios.system.product or "";
  boardProduct = smbios.board.product or "";

  isDellXps15_9570 = sysManufacturer == "Dell Inc." && sysProduct == "XPS 15 9570";
  isMsiMs7d77 = hasInfix "MS-7D77" boardProduct;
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
  ]);
}
