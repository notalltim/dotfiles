{
  flake = {
    nixosModules.user-tgallion = ./user.nix;
    homeModules.user-tgallion = ./.;
  };
}
