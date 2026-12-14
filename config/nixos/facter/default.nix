{
  config,
  lib,
  options,
  ...
}:
let
  inherit (lib) mkDefault mkIf;
  hostPath = if (options.baseline ? host) then config.baseline.host.hostPath or null else null;
  hostFacterPath = if hostPath != null then hostPath + "/facter.json" else null;
  hasHostFacter = hostFacterPath != null && builtins.pathExists hostFacterPath;
in
{
  imports = [
    ./disk.nix
    ./graphics.nix
    ./peripherals.nix
    ./quirks.nix
  ];

  # Automatically wire hosts/<host>/facter.json whenever present so hosts don't
  # need per-host hardware.facter.reportPath boilerplate or hardware.nix files.
  # Upstream hardware.facter.enable defaults to `report != {}`.
  config.hardware.facter.reportPath = mkIf hasHostFacter (mkDefault hostFacterPath);
}
