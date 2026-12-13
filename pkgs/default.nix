{ config, inputs, ... }: {
  perSystem = { system, pkgs, ... }: {
    legacyPackages = pkgs;
    packages.bootstrap = pkgs.bootstrap;
    apps.bootstrap = {
      type = "app";
      program = "${pkgs.bootstrap}/bin/bootstrap";
      meta.description = "Declaratively bootstrap or reprovision a NixOS host";
    };
    _module.args.pkgs = import inputs.nixpkgs {
      inherit system;
      overlays = [ config.flake.overlays.default ];
      config.allowUnfree = true;
    };
  };
}
