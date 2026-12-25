{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.baseline) host user;
  inherit (lib)
    head
    mkEnableOption
    mkIf
    removeSuffix
    ;
  cfg = config.baseline.secrets;

  userKeyPath = "${config.home.homeDirectory}/.config/agenix/id_${host.hostname}.agekey";

  agePqPkg = pkgs.writeShellApplication {
    name = "age";
    text = ''
      export AGE_PQC_REQUIRED=YES
      exec ${pkgs.age}/bin/age "$@"
    '';
  };
in
{
  options.baseline.secrets.enable = (mkEnableOption "Enable baseline secrets") // {
    default = true;
  };
  config = mkIf cfg.enable {
    # Used for enrolling keys, editing, and rotating secrets
    home = {
      packages = with pkgs; [
        age
        rage
        agenix-rekey
        age-plugin-fido2-hmac
        age-plugin-yubikey
        pinentry-qt
        rotate-secrets
      ];
      sessionVariables.AGE_PQC_REQUIRED = "YES";
    };

    services.yubikey-touch-detector = {
      enable = true;
      # socket.enable = true;
    };

    programs.nixvim = mkIf config.baseline.nixvim.enable {
      extraPlugins = [ pkgs.agenix-secret-nvim ];
      extraConfigLua =
        let
          masterIdentity = head config.age.rekey.masterIdentities;
        in
        ''
          require('age_secret').setup({
              recipient = "${removeSuffix "\n" masterIdentity.pubkey}", -- Replace with your AGE recipient
              identity = "${removeSuffix "\n" masterIdentity.identity}", -- Replace with the path to your AGE secret key
              tool = "rage"
          });
        '';
    };

    age = {
      identityPaths = [ userKeyPath ];
      package = agePqPkg;
      rekey = {
        hostPubkey = user.userPubkey;
        # This is needed because the default uses UID which is not known to home-manager
        cacheDir = "/tmp/agenix-rekey.${config.home.username}";
      };
      secrets.userKey = {
        rekeyFile = host.hostPath + "/${user.username}.age";
        generator = {
          script = "hostkey";
          tags = [
            "bootstrap-${host.hostname}"
            "host-deploy"
          ];
        };
        rotation = {
          companionFiles = [ (host.hostPath + "/${user.username}.pub") ];
          deployPath = userKeyPath;
          deployOwner = "${config.home.username}:users";
        };
      };
    };
    # Needed to allow derivation storageMode
    systemd.user.tmpfiles.rules = [
      "d ${config.age.rekey.cacheDir} 755 ${config.home.username} - - -"
    ];
  };
}
