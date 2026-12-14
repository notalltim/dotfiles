{ inputs, lib, ... }:
let
  inherit (lib)
    concatMapAttrs
    hasPrefix
    hasSuffix
    removeSuffix
    ;

  # Auto-discover top-level <name>.nix files and <name>/default.nix directories
  # inside a directory, skipping _-prefixed helpers and flake-module.nix.
  discoverModules =
    prefix: dir:
    concatMapAttrs (
      name: type:
      if hasPrefix "_" name || name == "flake-module.nix" then
        { }
      else if type == "regular" && hasSuffix ".nix" name then
        { "${prefix}${removeSuffix ".nix" name}" = dir + "/${name}"; }
      else if type == "directory" && builtins.pathExists (dir + "/${name}/default.nix") then
        { "${prefix}${name}" = dir + "/${name}"; }
      else
        { }
    ) (builtins.readDir dir);

  prefixAttrs = prefix: concatMapAttrs (name: value: { "${prefix}${name}" = value; });

  shared = discoverModules "shared-" ./shared;

  homeUpstream = prefixAttrs "upstream-" {
    inherit (inputs.spicetify-nix.homeManagerModules) spicetify;
    inherit (inputs.stylix.homeModules) stylix;
    inherit ((inputs.nixvim.homeModules or inputs.nixvim.homeManagerModules)) nixvim;
    agenix = inputs.agenix.homeManagerModules.default;
    agenix-rekey = import "${inputs.agenix-rekey}/modules/agenix-rekey.nix" inputs.nixpkgs;
  };

  nixosUpstream = prefixAttrs "upstream-" {
    inherit (inputs.home-manager.nixosModules) home-manager;
    disko = inputs.disko.nixosModules.default;
    impermanence = inputs.impermanence.nixosModules.impermanence;
    lanzaboote = inputs.lanzaboote.nixosModules.lanzaboote;
    agenix = inputs.agenix.nixosModules.default;
    agenix-rekey = inputs.agenix-rekey.nixosModules.default;
    inherit (inputs.stylix.nixosModules) stylix;
  };
in
{
  flake = {
    homeModules = discoverModules "config-" ./home // shared // homeUpstream;
    nixosModules = discoverModules "config-" ./nixos // shared // nixosUpstream;
  };
}
