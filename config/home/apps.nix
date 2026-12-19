# Stolen from @jmoo
{
  pkgs,
  config,
  lib,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkOption
    getExe
    mkDefault
    ;
  inherit (lib.types)
    nullOr
    package
    submodule
    attrsOf
    str
    ;
  mkAppOptions =
    {
      defaultName,
      enableDefault,
      enableDescription ? "Enable default app",
    }:
    appCfg: {
      enable = (mkEnableOption enableDescription) // {
        default = enableDefault appCfg;
      };

      name = mkOption {
        type = str;
        default = defaultName;
      };

      package = mkOption {
        type = nullOr package;
        default = null;
      };

      command = mkOption {
        type = nullOr str;
        default = if appCfg.package != null then getExe appCfg.package else null;
      };
    };

  appSubmodule = { name, config, ... }: {
    options = mkAppOptions {
      defaultName = name;
      enableDefault = _: true;
    } config;
  };

  osdSubmodule = { config, ... }: {
    options =
      (mkAppOptions {
        defaultName = "osd";
        enableDefault = appCfg: appCfg.package != null;
        enableDescription = "Enable on-screen display app";
      } config)
      // {
        commands = {
          volumeUp = mkOption {
            type = str;
            default = "wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+";
            description = "Command to raise output volume.";
          };

          volumeDown = mkOption {
            type = str;
            default = "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-";
            description = "Command to lower output volume.";
          };

          volumeMute = mkOption {
            type = str;
            default = "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
            description = "Command to toggle output volume mute.";
          };

          micMute = mkOption {
            type = str;
            default = "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle";
            description = "Command to toggle microphone mute.";
          };

          brightnessUp = mkOption {
            type = str;
            default = "brightnessctl s 10%+";
            description = "Command to raise display brightness.";
          };

          brightnessDown = mkOption {
            type = str;
            default = "brightnessctl s 10%-";
            description = "Command to lower display brightness.";
          };

          mediaNext = mkOption {
            type = str;
            default = "playerctl next";
            description = "Command to skip to the next media track.";
          };

          mediaPrev = mkOption {
            type = str;
            default = "playerctl previous";
            description = "Command to go to the previous media track.";
          };

          mediaPlayPause = mkOption {
            type = str;
            default = "playerctl play-pause";
            description = "Command to toggle media playback.";
          };
        };
      };
  };
in
{
  options.baseline.apps = mkOption {
    description = "Default apps";
    type = submodule {
      freeformType = attrsOf (submodule appSubmodule);
      options.osd = mkOption {
        description = "On-screen display (OSD) app and action commands.";
        type = submodule osdSubmodule;
        default = { };
      };
    };
    default = { };
  };

  config.baseline.apps = with pkgs; {
    terminal.package = mkDefault config.programs.kitty.package;
    bluetoothManager.package = mkDefault blueman;
    audioManager.package = mkDefault pavucontrol;
    launcher.package = mkDefault config.baseline.ulauncher.package;
    displayManager.package = mkDefault wdisplays;
    fileManager.package = mkDefault nemo;
    sessionManager.package = mkDefault config.programs.wlogout.package;
  };
}
