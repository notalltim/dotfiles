{ inputs }:
{
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;
in
{
  imports = [ "${modulesPath}/installer/cd-dvd/installation-cd-minimal.nix" ];

  networking = {
    hostName = "nixos-bootstrap";
    wireless.enable = lib.mkForce false;
    networkmanager = {
      enable = lib.mkDefault true;
      connectionConfig."ipv6.addr-gen-mode" = "eui64";
    };
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  services.openssh = {
    enable = true;
    hostKeys = [
      {
        path = "/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
    settings = {
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      KexAlgorithms = [
        "mlkem768x25519-sha256"
        "sntrup761x25519-sha512"
        "sntrup761x25519-sha512@openssh.com"
      ];
      Ciphers = [
        "aes256-gcm@openssh.com"
        "chacha20-poly1305@openssh.com"
      ];
      Macs = [
        "hmac-sha2-512-etm@openssh.com"
        "hmac-sha2-256-etm@openssh.com"
      ];
    };
  };

  users.users =
    let
      sshKey = builtins.readFile ../users/tgallion/id_ed25519.pub;
    in
    {
      root.openssh.authorizedKeys.keys = [ sshKey ];
      nixos.openssh.authorizedKeys.keys = [ sshKey ];
    };

  # YubiKey PIV + FIDO2 support for local agenix decryption on the USB
  services.pcscd = {
    enable = true;
    plugins = [ pkgs.ccid ];
  };
  services.udev.packages = [ pkgs.yubikey-personalization ];

  # Ensure TPM2 modules are available on the live USB
  boot.kernelModules = [
    "tpm_tis"
    "tpm_crb"
  ];

  environment.systemPackages = with pkgs; [
    age
    age-plugin-fido2-hmac
    age-plugin-yubikey
    agenix-rekey
    bootstrap
    cryptsetup
    efibootmgr
    efivar
    git
    inputs.disko.packages.${system}.disko
    jq
    nixos-facter
    parted
    rage
    sbctl
    tpm2-tools
    vim
  ];

  services.getty.helpLine = lib.mkAfter ''

    === Dotfiles Bootstrap ISO ===
    Wi-Fi:   nmtui   (or nmcli dev wifi connect <SSID> --ask)
    IPs:     ip -brief addr
    Remote:  From another NixOS host:
               nix run .#bootstrap -- --remote root@<IP-or-fe80::...%iface> <host>
    Local:   Clone dotfiles repo on this ISO, then:
               sudo bootstrap --local --flake /path/to/dotfiles <host>
    ==============================
  '';

  isoImage.squashfsCompression = "zstd -Xcompression-level 6";
  system.stateVersion = lib.trivial.release;
}
