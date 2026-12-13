{ lib, ... }:
let
  inherit (lib)
    concatMapAttrs
    hasPrefix
    hasSuffix
    removeSuffix
    ;

  discoverModules =
    dir:
    concatMapAttrs (
      name: type:
      if hasPrefix "_" name || name == "flake-module.nix" then
        { }
      else if type == "regular" && hasSuffix ".nix" name then
        { ${removeSuffix ".nix" name} = dir + "/${name}"; }
      else if type == "directory" && builtins.pathExists (dir + "/${name}/default.nix") then
        { ${name} = dir + "/${name}"; }
      else
        { }
    ) (builtins.readDir dir);
in
{
  flake = {
    homeModules = discoverModules ./home;
    nixosModules = discoverModules ./nixos;
  };
}
