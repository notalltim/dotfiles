{ config, lib, ... }: {
  imports = [ ./hardware.nix ];

  baseline = {
    disk = {
      enable = true;
      device = "/dev/vda";
      imageSize = "10G";
    };
    secureboot.enable = true;
    impermanence.enable = true;
  };

  users.users.tgallion = {
    isNormalUser = true;
    extraGroups = [ "wheel" ]; # Enable ‘sudo’ for the user.
    initialPassword = lib.mkIf (config.baseline.users.tgallion.passwordFile == null) "test";
  };
  boot.loader.timeout = 3;
  programs.fish.enable = true;
  system.stateVersion = "25.05";
}
