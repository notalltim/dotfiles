{
  lib,
  config,
  pkgs,
  options,
  baselineLib,
  ...
}:
let
  inherit (lib) mkDefault mkOption trim;
  inherit (lib.types) nullOr path str;
  inherit (baselineLib) mkPathReproducible;
  cfg = config.baseline.secrets;

  readRecipient = file: trim (builtins.readFile file);
in
{
  imports = [
    ./generators.nix
    ./rotation.nix
  ];

  options.baseline.secrets = {
    hostPubkey = mkOption {
      type = nullOr options.age.rekey.hostPubkey.type;
      default = null;
    };
    userPubkey = mkOption {
      type = nullOr options.age.rekey.hostPubkey.type;
      default = null;
      description = ''
        The user scope key to use for rekey
      '';
    };
    defaultIdentity = mkOption {
      type = path;
      apply = mkPathReproducible;
      default = ./identities/yubikey-33148791-piv-pq.pub;
    };
    defaultIdentityPubkey = mkOption {
      type = str;
      default = readRecipient ./identities/yubikey-33148791-piv-pq.recipient;
    };
  };

  config = {
    age = {
      rekey = {
        # Primary PQ hardware identity tried for decryption (also encrypted to via pubkey).
        masterIdentities = mkDefault [
          {
            identity = cfg.defaultIdentity;
            pubkey = cfg.defaultIdentityPubkey;
          }
        ];

        # Backup PQ hardware recipients used for encryption only (pass recipient strings
        # directly so agenix-rekey's ageWrapper never references non-GC-rooted source paths).
        extraEncryptionPubkeys = mkDefault [
          (readRecipient ./identities/yubikey-30665035-piv-pq.recipient)
          (readRecipient ./identities/yubikey-33339587-hmac-pq.recipient)
        ];

        # Keep rekeyed host secrets out of git (derived locally in cacheDir)
        storageMode = "derivation";

        # Hardware key plugins: YubiKey PIV (tagpq) & FIDO2-HMAC (-pq)
        agePlugins = with pkgs; [
          age-plugin-fido2-hmac
          age-plugin-yubikey
        ];
      };
    };
    nix.settings.extra-sandbox-paths = [ "${config.age.rekey.cacheDir}" ];
  };
}
