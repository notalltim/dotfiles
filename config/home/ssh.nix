{
  config,
  lib,
  baselineLib,
  ...
}:
let
  inherit (lib) mkIf mkOption mkEnableOption;
  inherit (lib.types) path;
  inherit (baselineLib) mkPathReproducible;
  cfg = config.baseline.ssh;
in
{
  options.baseline.ssh = {
    enable = mkEnableOption "Enable ssh handling";
    pubkey = mkOption {
      apply = mkPathReproducible;
      type = path;
    };
    privkey = mkOption { type = path; };
  };
  config = mkIf cfg.enable {
    age.secrets.ssh-key = {
      rekeyFile = cfg.privkey;
      path = "${config.home.homeDirectory}/.ssh/id_${config.home.username}";
      mode = "600";
      generator = {
        script = "ssh-key";
        tags = [
          "ssh"
          "local"
        ];
      };
    };
    home.file."${config.home.homeDirectory}/.ssh/id_${config.home.username}.pub".source = cfg.pubkey;

    services.ssh-agent.enable = true;
    # systemd.user.tmpfiles.rules = [ "d %h/.ssh 700 - - - -" ];
    programs.ssh = {
      enable = true;
      enableDefaultConfig = false;
      settings = {
        "Host *" = {
          ForwardAgent = true;
          AddKeysToAgent = "yes";
          IdentityFile = [ config.age.secrets.ssh-key.path ];
          # Prefer hybrid post-quantum KEX (ML-KEM-768 + X25519, sntrup761 + X25519)
          # with classical fallback for external hosts and visible weak-crypto warnings.
          KexAlgorithms = "mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org";
          # 256-bit symmetric ciphers (128-bit post-quantum strength against Grover)
          Ciphers = "aes256-gcm@openssh.com,chacha20-poly1305@openssh.com,aes256-ctr";
          MACs = "hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com";
          WarnWeakCrypto = "yes";
        };
      };
    };
  };
}
