{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) attrNames optionalString;
  inherit (config.baseline) host;
  persistPrefix = optionalString (config.baseline.impermanence.enable or false) (
    config.baseline.impermanence.persistPath or "/persist"
  );

  hostKeyPath = "${persistPrefix}/etc/agenix/${host.hostname}.agekey";

  agePqWrapper = pkgs.writeShellScript "age-pq-strict" ''
    export AGE_PQC_REQUIRED=YES
    exec ${pkgs.age}/bin/age "$@"
  '';
in
{
  age = {
    identityPaths = [ hostKeyPath ];
    ageBin = "${agePqWrapper}";
    rekey = {
      inherit (host) hostPubkey;
      cacheDir = "/tmp/agenix-rekey/${host.hostname}";
    };
    secrets.hostKey = {
      rekeyFile = host.hostPath + "/${host.hostname}.age";
      generator = {
        script = "hostkey";
        tags = [
          "bootstrap-${host.hostname}"
          "host-deploy"
        ];
      };
      rotation = {
        companionFiles = [ (host.hostPath + "/${host.hostname}.pub") ];
        deployPath = hostKeyPath;
      };
    };
  };
  systemd.tmpfiles.rules = [ "d ${config.age.rekey.cacheDir} 775 root wheel - -" ];
  # Required to set sandbox paths
  nix.settings.trusted-users = attrNames host.users;

  # Smart card (YubiKey PIV)
  services.pcscd = {
    enable = true;
    plugins = [ pkgs.ccid ];
  };
  services.udev.packages = with pkgs; [ yubikey-personalization ];
}
