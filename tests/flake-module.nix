{ inputs, lib, ... }:
let
  inherit (lib)
    concatMapAttrs
    hasPrefix
    hasSuffix
    removeSuffix
    ;
in
{
  perSystem = { pkgs, ... }: {
    checks = concatMapAttrs (
      name: type:
      if
        type == "regular" && hasSuffix ".nix" name && !hasPrefix "_" name && name != "flake-module.nix"
      then
        { ${removeSuffix ".nix" name} = import (./. + "/${name}") { inherit inputs pkgs; }; }
      else
        { }
    ) (builtins.readDir ./.);
  };
}
