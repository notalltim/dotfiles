{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (lib)
    types
    mkIf
    mkEnableOption
    mkOption
    ;

  cfg = config.baseline.ereader;
in
{
  options.baseline.ereader = {
    enable = mkEnableOption "ereader";
    calibrePlugins = mkOption {
      type = with types; listOf path;
      default = [ ];
      description = "List of plugins to install for calibre";
    };
    dpt = {
      serial = mkOption { type = types.str; };
      deviceid = mkOption { type = types.path; };
      privatekey = mkOption { type = types.path; };
    };

  };

  config = mkIf cfg.enable {
    age.secrets = {
      dpt-device-id = {
        rekeyFile = cfg.dpt.deviceid;
        path = "${config.xdg.configHome}/dpt/deviceid.dat";
      };
      dpt-private-key = {
        rekeyFile = cfg.dpt.privatekey;
        path = "${config.xdg.configHome}/dpt/privatekey.dat";
      };
    };

    home.packages = [
      pkgs.calibre
      pkgs.dpt-rp1-py
    ];

    xdg.configFile."dpt-rp1.conf".source = pkgs.writers.writeYAML "dpt-rp1.conf" {
      dptrp1 = {
        serial = "${cfg.dpt.serial}";
        client-id = "${config.xdg.configHome}/dpt/deviceid.dat";
        key = "${config.xdg.configHome}/dpt/privatekey.dat";
      };
    };

    systemd.user.services = {
      dptmount = {
        Unit = {
          Description = "Mount dpt-rp1 device";
        };

        Service =
          let
            mountDir = "${config.xdg.userDirs.documents}/dpt/";
          in
          {
            ExecStartPre = "${lib.getExe' pkgs.coreutils "mkdir"} -p ${mountDir}";
            ExecStart = "${lib.getExe' pkgs.dpt-rp1-py "dptmount"} ${mountDir}";
            ExecStopPost = "-/run/wrappers/bin/fusermount -u ${mountDir}";
          };
      };

      dptmount-watcher = {
        Unit = {
          Description = "Watch for Sony Digital Paper via DNS-SD";
          After = [ "default.target" ];
        };

        Service = {
          Type = "simple";
          Restart = "always";
          RestartSec = "5s";
          ExecStart = pkgs.writeShellScript "dptmount-watcher" ''
            ${lib.getExe' pkgs.avahi "avahi-browse"} -p -d local _digitalpaper._tcp -r | \
              while IFS=';' read -r event iface proto name type domain hostname address port txt; do
                case "$event" in
                  "=")
                    # Only act on IPv4 address records (avoids fe80:: without zone ID)
                    [[ "$address" == *:* ]] && continue

                    # Verify port 8080 is live so stale 4500s PTR records don't trigger a dead mount
                    if ${lib.getExe' pkgs.netcat-openbsd "nc"} -z -w 2 "$address" "$port" 2>/dev/null; then
                      ${lib.getExe' pkgs.systemd "systemctl"} --user is-active --quiet dptmount.service || \
                        ${lib.getExe' pkgs.systemd "systemctl"} --user start dptmount.service
                    fi
                    ;;
                  "-")
                    ${lib.getExe' pkgs.systemd "systemctl"} --user is-active --quiet dptmount.service && \
                      ${lib.getExe' pkgs.systemd "systemctl"} --user stop dptmount.service
                    ;;
                esac
              done
          '';
        };

        Install = {
          WantedBy = [ "default.target" ];
        };
      };
    };

    # home.activation.installCalibrePlugins = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    #   plugin_hash="${(builtins.concatStringsSep "" cfg.calibrePlugins)}"
    #   marker="$HOME/.config/calibre/.plugins-installed-hash"
    #   if [ ! -f "$marker" ] || [ "$(cat "$marker")" != "$plugin_hash" ]; then
    #     for plugin in ${
    #       lib.concatMapStringsSep " " (plugin: builtins.toString plugin) cfg.calibrePlugins
    #     }; do
    #       $DRY_RUN_CMD ${lib.getExe' pkgs.calibre "calibre-customize"} -a "$plugin"
    #     done
    #     echo -n "$plugin_hash" > "$marker"
    #   fi
    # '';
  };
}
