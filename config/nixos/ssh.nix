# Post-quantum OpenSSH daemon hardening.
#
# Automatically applies whenever a host enables `services.openssh.enable`:
# - Restricts key exchange strictly to hybrid post-quantum algorithms
#   (ML-KEM-768 + X25519, sntrup761 + X25519) to mitigate Save-Now-Decrypt-Later
# - Restricts symmetric ciphers to 256-bit AEAD algorithms (128-bit PQ strength)
# - Uses Ed25519-only host keys (persisted under /persist when impermanence is enabled)
{ config, lib, ... }:
let
  inherit (lib) mkDefault mkIf optionalString;
  persistPrefix = optionalString (config.baseline.impermanence.enable or false) (
    config.baseline.impermanence.persistPath or "/persist"
  );
in
{
  config.services.openssh = mkIf config.services.openssh.enable {
    # Drop legacy RSA host keys; persist Ed25519 directly under /persist when
    # impermanence is enabled so SSH identity survives root wipes cleanly.
    hostKeys = mkDefault [
      {
        path = "${persistPrefix}/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];

    settings = {
      KexAlgorithms = mkDefault [
        "mlkem768x25519-sha256"
        "sntrup761x25519-sha512"
        "sntrup761x25519-sha512@openssh.com"
      ];
      Ciphers = mkDefault [
        "aes256-gcm@openssh.com"
        "chacha20-poly1305@openssh.com"
      ];
      Macs = mkDefault [
        "hmac-sha2-512-etm@openssh.com"
        "hmac-sha2-256-etm@openssh.com"
      ];
      PasswordAuthentication = mkDefault false;
      KbdInteractiveAuthentication = mkDefault false;
      PermitRootLogin = mkDefault "prohibit-password";
    };
  };
}
