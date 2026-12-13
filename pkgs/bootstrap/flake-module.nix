{
  perSystem = { pkgs, ... }: {
    packages.bootstrap = pkgs.bootstrap;
    apps.bootstrap = {
      type = "app";
      program = "${pkgs.bootstrap}/bin/bootstrap";
      meta.description = "Declaratively bootstrap or reprovision a NixOS host";
    };
  };
}
