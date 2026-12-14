{
  self,
  lib,
  config,
  pkgs,
  flakeSource ? null,
  host,
  ...
}:
let
  inherit (lib)
    genAttrs
    attrValues
    attrNames
    concatMapAttrs
    mapAttrs
    mkMerge
    optionalAttrs
    ;
  inherit (config) baseline;
in
{
  stylix.homeManagerIntegration = {
    autoImport = false;
    followSystem = false;
  };
  home-manager = {
    backupFileExtension = "bak";
    useGlobalPkgs = true;
    useUserPackages = true;
    sharedModules = attrValues self.homeModules ++ [
      baseline.homeCommon
      {
        baseline.host = config.baseline.host;
        baseline.nix.flakeSource = flakeSource;
      }
    ];
    extraSpecialArgs = { inherit self host flakeSource; };
    users = genAttrs (attrNames baseline.host.users) (name: _: { _module.args.user = name; });
  };
  age.secrets = concatMapAttrs (
    name: user:
    optionalAttrs (user.baseline.user.passwordFile != null) {
      "user-password-${name}" = {
        rekeyFile = user.baseline.user.passwordFile;
        generator = {
          script = "password";
          tags = [
            "password"
            "interactive"
          ];
        };
      };
    }
  ) config.home-manager.users;
  users.users = mapAttrs (
    name: user:
    let
      userspec = user.baseline;
    in
    mkMerge [
      (_: baseline.userCommon)
      (_: userspec.userModule)
      {
        isNormalUser = true;
        description = userspec.user.fullName;
        extraGroups = [ "wheel" ];
        shell = pkgs.fish;
      }
      (optionalAttrs (userspec.user.passwordFile != null) {
        hashedPasswordFile = config.age.secrets."user-password-${name}".path;
      })
    ]
  ) config.home-manager.users;
}
