{
  lib,
  stdenv,
  writeShellApplication,
  age,
  age-plugin-fido2-hmac,
  age-plugin-yubikey,
  agenix-rekey,
  coreutils,
  curl,
  git,
  gnugrep,
  jq,
  mkpasswd,
  nix,
  openssh,
  rage,
}:
writeShellApplication {
  name = "rotate-secrets";
  runtimeInputs = [
    age
    age-plugin-fido2-hmac
    age-plugin-yubikey
    agenix-rekey
    coreutils
    curl
    git
    gnugrep
    jq
    mkpasswd
    nix
    openssh
    rage
  ];
  text = ''
    SYSTEM=${lib.escapeShellArg stdenv.hostPlatform.system}
    ${builtins.readFile ./rotate-secrets.sh}
  '';
}
