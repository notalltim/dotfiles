{
  pkgs,
  config,
  lib,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkPackageOption
    mkIf
    mkDefault
    getExe'
    ;
  cfg = config.baseline.swayosd;
  swayosdClient = getExe' cfg.package "swayosd-client";

  swayosdStyle =
    with config.lib.stylix.colors;
    pkgs.writeText "swayosd-style.css" ''
      window#osd {
        border-radius: 10px;
        border: 2px solid #${base0D-hex};
        background: rgba(${base00-rgb-r}, ${base00-rgb-g}, ${base00-rgb-b}, 0.9);
      }

      window#osd #container {
        margin: 16px;
      }

      window#osd image,
      window#osd label {
        color: #${base05-hex};
        font-family: "${config.stylix.fonts.sansSerif.name}";
      }

      window#osd progressbar:disabled,
      window#osd image:disabled {
        opacity: 0.5;
      }

      window#osd progressbar,
      window#osd segmentedprogress {
        min-height: 6px;
        border-radius: 999px;
        background: transparent;
        border: none;
      }

      window#osd trough,
      window#osd segment {
        min-height: inherit;
        border-radius: inherit;
        border: none;
        background: #${base02-hex};
      }

      window#osd progress,
      window#osd segment.active {
        min-height: inherit;
        border-radius: inherit;
        border: none;
        background: #${base0D-hex};
      }

      window#osd segment {
        margin-left: 8px;
      }

      window#osd segment:first-child {
        margin-left: 0;
      }
    '';
in
{
  options.baseline.swayosd = {
    enable = mkEnableOption "Enable swayosd home-manager configuration";
    package = mkPackageOption pkgs "swayosd" { };
  };

  config = mkIf cfg.enable {
    services.swayosd = {
      enable = true;
      inherit (cfg) package;
      stylePath = mkIf config.baseline.stylix.enable (mkDefault swayosdStyle);
      topMargin = mkDefault 0.95;
    };

    baseline.apps.osd = {
      package = mkDefault cfg.package;
      command = mkDefault swayosdClient;
      commands = mkIf config.baseline.apps.osd.enable {
        volumeUp = mkDefault "${swayosdClient} --output-volume raise";
        volumeDown = mkDefault "${swayosdClient} --output-volume lower";
        volumeMute = mkDefault "${swayosdClient} --output-volume mute-toggle";
        micMute = mkDefault "${swayosdClient} --input-volume mute-toggle";
        brightnessUp = mkDefault "${swayosdClient} --brightness raise";
        brightnessDown = mkDefault "${swayosdClient} --brightness lower";
        mediaNext = mkDefault "${swayosdClient} --playerctl next";
        mediaPrev = mkDefault "${swayosdClient} --playerctl prev";
        mediaPlayPause = mkDefault "${swayosdClient} --playerctl play-pause";
      };
    };
  };
}
