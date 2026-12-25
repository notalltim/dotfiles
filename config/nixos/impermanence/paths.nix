# Reactive persistence definitions for baseline.impermanence.
#
# Paths declared here automatically react to whichever NixOS services/features
# are enabled on a host, and only take effect when baseline.impermanence.enable
# is true. Hosts or modules can also append custom paths via
# baseline.impermanence.{directories,files}.
{ config, lib, ... }:
let
  inherit (lib)
    genAttrs
    mkIf
    optional
    optionals
    ;
  cfg = config.baseline.impermanence;
  hostUsers = builtins.attrNames (config.baseline.host.users or { });
in
{
  config = {
    baseline.impermanence = {
      files = [ "/etc/machine-id" ];

      # Note: /var/lib/fprint is intentionally omitted because
      # modules/nixos/fingerprint.nix deploys fingerprints declaratively via
      # age.secrets on every boot.
      directories = [
        "/var/lib/nixos"
        "/var/lib/systemd"
      ]
      ++ optional (config.boot.lanzaboote.enable or false) {
        directory = config.boot.lanzaboote.pkiBundle;
        mode = "0700";
      }
      ++ optionals config.networking.networkmanager.enable [
        {
          directory = "/etc/NetworkManager/system-connections";
          mode = "0700";
        }
        "/var/lib/NetworkManager"
      ]
      ++ optional config.hardware.bluetooth.enable {
        directory = "/var/lib/bluetooth";
        mode = "0700";
      }
      ++ optional config.services.hardware.bolt.enable "/var/lib/boltd"
      ++ optionals config.services.printing.enable [
        "/var/lib/cups"
        "/etc/cups"
      ]
      ++ optional config.services.fwupd.enable "/var/lib/fwupd"
      ++ optional config.services.upower.enable "/var/lib/upower"
      ++ optional config.services.colord.enable "/var/lib/colord";
    };

    # When ephemeralHome is enabled, seed essential user state so SSH/agenix/GPG/dotfiles
    # survive out of the box; hosts/users can append additional paths under
    # environment.persistence."/persist".users.<name> or home.persistence.
    environment.persistence = mkIf (cfg.enable && cfg.ephemeralHome) {
      ${cfg.persistPath}.users = genAttrs hostUsers (_: {
        directories = [
          {
            directory = ".config/agenix";
            mode = "0700";
          }
          {
            directory = ".ssh";
            mode = "0700";
          }
          {
            directory = ".gnupg";
            mode = "0700";
          }
          "dotfiles"
        ];
      });
    };
  };
}
