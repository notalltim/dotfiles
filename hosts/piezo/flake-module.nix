{
  baseline.hosts.piezo = {
    path = ./.;
    nixosModule = ./host.nix;
    extraModules = [ ./. ];
  };
}
