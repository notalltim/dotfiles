{
  config,
  pkgs,
  lib,
  baselineLib,
  ...
}:

let
  colors = config.lib.stylix.colors.withHashtag;
  fonts = config.stylix.fonts;
  inherit (baselineLib.hypr) mkMultiArgFunction;

  # Automatically pick the icon theme matching your Stylix polarity
  iconTheme =
    if config.stylix.polarity == "light" then
      config.stylix.iconTheme.light
    else
      config.stylix.iconTheme.dark;

  # Generate a KColorScheme file from Stylix's Base16 palette
  stylixColorScheme = pkgs.writeText "stylix.colors" ''
    [General]
    ColorScheme=Stylix
    Name=Stylix

    [Colors:Window]
    BackgroundNormal=${colors.base00}
    BackgroundAlternate=${colors.base01}
    ForegroundNormal=${colors.base05}
    ForegroundInactive=${colors.base03}
    ForegroundActive=${colors.base0D}
    ForegroundLink=${colors.base0D}
    ForegroundVisited=${colors.base0E}
    ForegroundNegative=${colors.base08}
    ForegroundNeutral=${colors.base0A}
    ForegroundPositive=${colors.base0B}
    DecorationFocus=${colors.base0D}
    DecorationHover=${colors.base0C}

    [Colors:View]
    BackgroundNormal=${colors.base01}
    BackgroundAlternate=${colors.base02}
    ForegroundNormal=${colors.base05}
    ForegroundInactive=${colors.base03}
    ForegroundActive=${colors.base0D}
    ForegroundLink=${colors.base0D}
    ForegroundVisited=${colors.base0E}
    ForegroundNegative=${colors.base08}
    ForegroundNeutral=${colors.base0A}
    ForegroundPositive=${colors.base0B}
    DecorationFocus=${colors.base0D}
    DecorationHover=${colors.base0C}

    [Colors:Button]
    BackgroundNormal=${colors.base02}
    BackgroundAlternate=${colors.base03}
    ForegroundNormal=${colors.base05}
    ForegroundInactive=${colors.base03}
    ForegroundActive=${colors.base0D}
    DecorationFocus=${colors.base0D}
    DecorationHover=${colors.base0C}

    [Colors:Selection]
    BackgroundNormal=${colors.base0D}
    BackgroundAlternate=${colors.base0D}
    ForegroundNormal=${colors.base00}
    ForegroundInactive=${colors.base01}
  '';
in
{
  # 1. Keep Stylix's Qt target active so it manages qt5ct for Qt5 apps
  stylix.targets.qt = {
    enable = true;
    platform = "qtct";
  };

  # 2. Install Qt6 engine & Qt5 fallback platform theme packages
  home.packages = with pkgs; [
    hyprqt6engine
    libsForQt5.qt5ct
  ];

  # 3. Configure hyprland-qt-support for Hyprland QML utilities
  # (Colors are inherited automatically from hyprqt6engine)
  programs.hyprland-qt-support = {
    enable = true;
    settings = {
      roundness = 1; # 0 to 3
      border_width = 1; # 0 to 3
      reduce_motion = false;
    };
  };

  # 4. Generate ~/.config/hypr/hyprqt6engine.conf from Stylix values
  xdg.configFile."hypr/hyprqt6engine.conf".text = ''
    theme {
      color_scheme = ${stylixColorScheme}
      icon_theme = ${iconTheme}
      style = Fusion
      font = ${fonts.sansSerif.name}
      font_size = ${toString fonts.sizes.applications}
      font_fixed = ${fonts.monospace.name}
      font_fixed_size = ${toString fonts.sizes.terminal}
    }
  '';

  # 5. Propagate environment variables to shell, systemd/UWSM, and Hyprland
  home.sessionVariables = {
    QT_QPA_PLATFORMTHEME = lib.mkForce "hyprqt6engine:qt5ct";
    QT_QUICK_CONTROLS_STYLE = "org.hyprland.style";
  };

  wayland.windowManager.hyprland.settings.env = [
    (mkMultiArgFunction [
      "QT_QPA_PLATFORMTHEME"
      "hyprqt6engine:qt5ct"
    ])
    (mkMultiArgFunction [
      "QT_QUICK_CONTROLS_STYLE"
      "org.hyprland.style"
    ])
  ];
}
