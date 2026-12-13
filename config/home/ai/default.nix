{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.baseline.ai;
in
{
  options.baseline.ai = {
    enable = lib.mkEnableOption "Enable ai setup";
  };

  config = lib.mkIf cfg.enable { home.packages = with pkgs; [ antigravity-cli ]; };
}
