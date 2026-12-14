{
  pkgs,
  config,
  lib,
  ...
}:
let
  inherit (config.baseline.users) tgallion;
  inherit (config.baseline) host user;
  inherit (lib) mkIf;
  gpuWrapCheck = config.lib.nixGL.wrap;
in
mkIf (user.name == "tgallion") {

  home = {
    stateVersion = "24.11";
    homeDirectory = "/home/${tgallion.username}";
    inherit (tgallion) username;
    enableDebugInfo = true;

    packages = with pkgs; [
      (gpuWrapCheck kicad)
      (gpuWrapCheck freecad)
      jellyfin-media-player
      discord
      radeontop
      audacity
      kanshi
      read-edid
      edid-decode
      shikane
      pciutils
      glib
      avahi
      mpvpaper
    ];
  };
  programs.fish.functions = {
    sudos = {
      body = ''command sudo env "PATH=\$PATH" $argv'';
      wraps = "sudo";
    };
  };

  age.secrets = {
    cachix-authtoken = {
      intermediary = true;
      rekeyFile = ./secrets/cachix-authtoken.age;
      generator = {
        script = "cachix-token";
        tags = [
          "tokens"
          "cachix"
          "interactive"
        ];
      };
    };
    github-token = {
      intermediary = true;
      rekeyFile = ./secrets/github-token.age;
      generator = {
        script = "github-token";
        tags = [
          "tokens"
          "github"
          "interactive"
        ];
      };
    };
    gitlab-token = {
      intermediary = true;
      rekeyFile = ./secrets/gitlab-token.age;
      generator = {
        script = "gitlab-token";
        tags = [
          "tokens"
          "gitlab"
        ];
      };
      rotation.passPreviousFile = true;
    };
    ssh-key.rotation.companionFiles = [ ./id_ed25519.pub ];
  };

  # Common config expressed as basic modules
  baseline = {
    ai.enable = true;
    nixvim = {
      enableAll = true;
      completion.codeium.apikey = ./secrets/codeium-apikey.age;
      enableWayland = true;
    };
    kitty.enableKeybind = true;
    home-manager.enable = true;
    nix.enable = true; # TODO: this does not cover the case I want it does not control the nix version
    tools.enable = true;
    terminal.enable = true;
    non-nixos = {
      enable = host.platform != "nixos";
    };
    ssh = {
      enable = true;
      pubkey = ./id_ed25519.pub;
      privkey = ./secrets/ssh-key-home.age;
    };
    firefox = {
      enable = true;
    };
    stylix.enable = true;
    spotify = {
      enable = true;
    };
    obs-studio.enable = true;

    ereader = {
      enable = true;
      calibrePlugins = [
        pkgs.dedrm-plugin
        pkgs.acsm-calibre-plugin
      ];
      dpt = {
        serial = "5026958";
        deviceid = ./secrets/dpt-deviceid.age;
        privatekey = ./secrets/dpt-private-key.age;
      };
    };
  };

  services.gpg-agent.enable = true;
  programs.gpg.enable = true;

  programs.git.settings.user = {
    email = "timbama@gmail.com";
    name = tgallion.fullName;
  };

  services.auto-gc-roots = {
    automatic = true;
    flakes = {
      "self" = {
        url = "path:${config.baseline.nix.flakeSource}";
        outputs = [
          "legacyPackages.x86_64-linux.hello"
          {
            path = "legacyPackages.x86_64-linux.hello-cpp";
            keepBuildDependencies = true;
            # additionalOutputs = [ "debug" ];
          }
        ];

      };
      "github:notalltim/dotfiles".outputs = [ "nixosConfigurations.aurora.config.system.build.toplevel" ];
    };
  };

  # nixseparatedebuginfod2 seems far more limited at the moment since
  # cachix does not support index-debug-info
  services.nixseparatedebuginfod.package = pkgs.nixseparatedebuginfod;
  nix = {
    access-tokens = {
      file = ./secrets/access-tokens.age;
      tokens = [
        {
          url = "github.com";
          secret = config.age.secrets.github-token;
        }
        {
          url = "gitlab.com";
          tokenType = "PAT";
          secret = config.age.secrets.gitlab-token;
        }
      ];
    };
    settings = {
      substituters = [ "https://nix-community.cachix.org" ];
      trusted-public-keys = [ "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=" ];
    };
    netrc = {
      file = ./secrets/netrc.age;
      logins = [
        {
          url = "hyprland.cachix.org";
          pubkey = "hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc=";
          secret = config.age.secrets.cachix-authtoken;
        }
      ];
    };
  };
}
