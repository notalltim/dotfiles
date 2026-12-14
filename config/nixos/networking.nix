{
  lib,
  config,
  pkgs,
  ...
}:
let
  inherit (lib) mkIf mkDefault mkEnableOption;
  cfg = config.baseline.networking;
in
{
  options.baseline.networking = {
    enable = mkEnableOption "Basline networking config";

  };

  config = mkIf cfg.enable {

    # Interface management
    networking.networkmanager = {
      enable = true;
      # Keep deterministic MAC-derived EUI-64 fe80:: link-local addresses
      # so remote kexec/bootstrap stays reachable even if DHCP IPv4 changes.
      connectionConfig."ipv6.addr-gen-mode" = mkDefault "eui64";
    };
    baseline.homeCommon.services.network-manager-applet.enable = mkDefault true;
    baseline.userCommon.extraGroups = [
      "networkmanager"
      "wireshark"
    ];
    # mDNS
    services.avahi = {
      enable = true;
      nssmdns4 = true;
      nssmdns6 = true;
    };
    # Debugging
    programs.wireshark = {
      package = pkgs.wireshark;
      enable = true;
      usbmon.enable = true;
    };

  };

}
