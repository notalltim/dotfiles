{ self, lib, ... }: {
  perSystem =
    { pkgs, ... }:
    let
      manifest = import ./manifest.nix { inherit lib self; };
      rotateSecretsPkg = pkgs.rotate-secrets.overrideAttrs (old: {
        passthru = (old.passthru or { }) // {
          inherit manifest;
        };
      });
    in
    {
      packages.rotate-secrets = rotateSecretsPkg;
      apps.rotate-secrets = {
        type = "app";
        program = "${rotateSecretsPkg}/bin/rotate-secrets";
        meta.description = "Inspect and rotate agenix-rekey secrets safely";
      };
    };
}
