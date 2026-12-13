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
    foldl'
    mapAttrs
    mapAttrs'
    mkOption
    nameValuePair
    types
    ;
  inherit (fileset) toSource unions;

  # Minimal flake source for nixpkgs registry, NIX_PATH, and auto-gc-roots.
  # Because flake.nix discovers flake-module.nix files via import-tree, this
  # minimal tree only needs overlays/ and pkgs/ to expose legacyPackages without
  # invalidating on host, user, config, module, installer, or test edits.
  flakeSource = toSource {
    root = ../.;
    fileset = unions [
      ../default.nix
      ../flake.nix
      ../flake.lock
      ../overlays
      ../pkgs
    ];
  };

  inherit (config) flake;
  hosts = config.baseline.hosts;

  hostSubmodule = { config, ... }: {
    options = {
      path = mkOption {
        type = types.path;
        description = "Path to the host directory (typically ./.).";
      };
      system = mkOption {
        type = types.str;
        default = "x86_64-linux";
        description = "Target system architecture for this host.";
      };
      nixosModule = mkOption {
        type = types.path;
        default = config.path;
        description = "NixOS module exported as flake.nixosModules.host-<name>.";
      };
      homeModule = mkOption {
        type = types.path;
        default = config.path + "/host.nix";
        description = "Home Manager module exported as flake.homeModules.host-<name>.";
      };
      extraModules = mkOption {
        type = types.listOf types.deferredModule;
        default = [ ];
        description = "Additional NixOS modules imported only for this host.";
      };
      homeUsers = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Users exposed as standalone flake.homeConfigurations.<user>@<host>.";
      };
    };
  };

  mkNixOSHost =
    host: hostCfg:
    withSystem hostCfg.system (
      { system, pkgs, ... }:
      inputs.nixpkgs.lib.nixosSystem {
        inherit system pkgs;
        modules = builtins.attrValues flake.nixosModules ++ hostCfg.extraModules;
        specialArgs = { inherit self host flakeSource; };
      }
    );

  mkHomeManagerHost = system: user: host: {
    "${user}@${host}" = withSystem system (
      { pkgs, ... }:
      inputs.home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        modules = builtins.attrValues flake.homeModules;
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
  options.baseline.hosts = mkOption {
    type = types.attrsOf (types.submodule hostSubmodule);
    default = { };
    description = "Declarative NixOS and standalone Home Manager host registrations.";
  };

  config.flake = {
    nixosConfigurations = mapAttrs mkNixOSHost hosts;

    homeConfigurations = concatMapAttrs (
      host: hostCfg:
      foldl' (acc: user: acc // mkHomeManagerHost hostCfg.system user host) { } hostCfg.homeUsers
    ) hosts;

    nixosModules = mapAttrs' (host: hostCfg: nameValuePair "host-${host}" hostCfg.nixosModule) hosts;

    homeModules = mapAttrs' (host: hostCfg: nameValuePair "host-${host}" hostCfg.homeModule) hosts;
  };
}
