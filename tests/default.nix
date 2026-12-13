{ inputs, ... }: {
  perSystem = { pkgs, ... }: {
    checks = {
      bootstrap-local = import ./bootstrap-local.nix { inherit inputs pkgs; };
      bootstrap-backup-password = import ./bootstrap-backup-password.nix { inherit inputs pkgs; };
      bootstrap-remote-usb = import ./bootstrap-remote-usb.nix { inherit inputs pkgs; };
      bootstrap-remote-nixos = import ./bootstrap-remote-nixos.nix { inherit inputs pkgs; };
      bootstrap-cli-coverage = import ./bootstrap-cli-coverage.nix { inherit inputs pkgs; };
      installer-iso-boot = import ./installer-iso.nix { inherit inputs pkgs; };
    };
  };
}
