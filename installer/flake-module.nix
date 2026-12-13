{ inputs, ... }: {
  perSystem =
    { system, pkgs, ... }:
    let
      installerSystem = inputs.nixpkgs.lib.nixosSystem {
        inherit system pkgs;
        modules = [ (import ./module.nix { inherit inputs; }) ];
      };
    in
    {
      packages.installer-iso = installerSystem.config.system.build.isoImage;
    };
}
