{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkIf;

  cfg = config.baseline.swayosd;
in
{
  config = mkIf cfg.anyEnabled {
    # Install polkit actions/rules (via /share/polkit-1), D-Bus policy/activation,
    # backlight udev rules, and the libinput backend system service.
    environment.systemPackages = [ pkgs.swayosd ];
    services = {
      dbus.packages = [ pkgs.swayosd ];
      udev.packages = [ pkgs.swayosd ];
    };
    systemd = {
      packages = [ pkgs.swayosd ];
      services.swayosd-libinput-backend.wantedBy = [ "graphical.target" ];
    };
  };
}
