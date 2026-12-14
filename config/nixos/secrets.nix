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
in
{

  # users.groups.secrets.members = attrNames host.users;
  # Avoid issue where the nix build user owns the secrets
  age = {
    identityPaths = [ "${persistPrefix}/etc/ssh/ssh_${host.hostname}_ed25519_key" ];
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
        deployPath = "${persistPrefix}/etc/ssh/ssh_${host.hostname}_ed25519_key";
      };
    };
  };
  systemd.tmpfiles.rules = [ "d ${config.age.rekey.cacheDir} 775 root wheel - -" ];
  # Required to set sandbox paths
  nix.settings.trusted-users = attrNames host.users;

  # Smart card (yubi key PIV)
  services.pcscd = {
    enable = true;
    plugins = [ pkgs.ccid ];
  };
  services.udev.packages = with pkgs; [ yubikey-personalization ];
}
