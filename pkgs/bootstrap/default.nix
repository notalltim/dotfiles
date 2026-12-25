{
  lib,
  writeShellApplication,
  age,
  age-plugin-fido2-hmac,
  age-plugin-yubikey,
  agenix-rekey,
  coreutils,
  cryptsetup,
  disko,
  gawk,
  git,
  glibc,
  gnugrep,
  iproute2,
  jq,
  nix,
  nixos-anywhere,
  nixos-facter,
  nixos-install-tools,
  openssh,
  openssl,
  rage,
  systemd,
  util-linux,
}:
writeShellApplication {
  name = "bootstrap";
  runtimeInputs = [
    age
    age-plugin-fido2-hmac
    age-plugin-yubikey
    agenix-rekey
    coreutils
    cryptsetup
    disko
    gawk
    git
    glibc.bin
    gnugrep
    iproute2
    jq
    nix
    nixos-anywhere
    nixos-facter
    nixos-install-tools
    openssh
    openssl
    rage
    systemd
    util-linux
  ];
  text = ''
    TEMPLATES_DIR=${lib.escapeShellArg ./templates}
    DEFAULT_STATE_VERSION=${lib.escapeShellArg lib.trivial.release}
    ${builtins.readFile ./bootstrap.sh}
  '';
}
