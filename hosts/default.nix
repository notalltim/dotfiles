{
  inputs,
  withSystem,
  config,
  self,
  lib,
  ...
}:
let
  inherit (lib)
    concatMapAttrs
    fileset
    mapAttrs
    mapAttrs'
    nameValuePair
    ;
  inherit (fileset) toSource unions;

  # Minimal flake source for nixpkgs registry / nix-path reproducibility
  flakeSource = toSource {
    root = ../.;
    fileset = unions [
      ../default.nix
      ../flake.nix
      ../flake.lock
      ../overlays
      ../pkgs
      ../config/default.nix
      ../modules/default.nix
      ../hosts/default.nix
      ../users/default.nix
      ../installer/default.nix
      ../tests/default.nix
    ];
  };

  inherit (config) flake;

  # Register NixOS hosts here. A standard facter-based host only needs:
  #   <hostname> = { };
  nixosHosts = {
    aurora = { };
    corona = {
      extraModules = [ ./corona/hardware.nix ];
      homeUsers = [ "tgallion" ];
    };
    piezo = {
      nixosModule = ./piezo/host.nix;
      extraModules = [ ./piezo ];
    };
  };

  mkNixOSHost =
    host:
    {
      extraModules ? [ ],
      ...
    }:
    withSystem "x86_64-linux" (
      { system, pkgs, ... }:
      inputs.nixpkgs.lib.nixosSystem {
        inherit system pkgs;
        modules = builtins.attrValues flake.nixosModules ++ extraModules;
        specialArgs = { inherit self host flakeSource; };
      }
    );

  mkHomeManagerHost = user: host: {
    "${user}@${host}" = withSystem "x86_64-linux" (
      { pkgs, ... }:
      inputs.home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        modules = builtins.attrValues config.flake.homeModules;
        extraSpecialArgs = {
          inherit
            self
            host
            user
            flakeSource
            ;
        };
      }
    );
  };
in
{
  flake = {
    nixosConfigurations = mapAttrs mkNixOSHost nixosHosts;

    homeConfigurations = concatMapAttrs (
      host:
      {
        homeUsers ? [ ],
        ...
      }:
      lib.foldl' (acc: user: acc // mkHomeManagerHost user host) { } homeUsers
    ) nixosHosts;

    nixosModules = mapAttrs' (
      host:
      {
        nixosModule ? ./${host},
        ...
      }:
      nameValuePair "host-${host}" nixosModule
    ) nixosHosts;

    homeModules = mapAttrs' (
      host:
      {
        homeModule ? ./${host}/host.nix,
        ...
      }:
      nameValuePair "host-${host}" homeModule
    ) nixosHosts;
  };
}
