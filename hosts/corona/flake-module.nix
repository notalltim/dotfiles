{
  baseline.hosts.corona = {
    path = ./.;
    extraModules = [ ./hardware.nix ];
    homeUsers = [ "tgallion" ];
  };
}
