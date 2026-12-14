{
  description = "Home Manager configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    # Manage user level configuration
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Unified styling
    stylix = {
      url = "github:nix-community/stylix/release-26.11";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-parts.follows = "flake-parts";
        nur.follows = "nur";
      };
    };
    # Nix driven neovim config
    nixvim = {
      url = "github:nix-community/nixvim/nixos-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
    # End of the deps that require using the same release of nixpkgs

    # Lots of stuff but firefox addons for now
    nur = {
      url = "github:nix-community/NUR";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-parts.follows = "flake-parts";
      };
    };
    # Styling for spofity
    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Non-nixos GPU support
    nixgl = {
      url = "github:nix-community/nixGL";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    fenix = {
      url = "github:nix-community/fenix/monthly";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Index of nixpkgs
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Declarative disk partitioning
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Ephemeral root with declarative persistence
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };
    # UEFI Secure Boot & Measured Boot for NixOS
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Hardware specific modules
    nixos-hardware.url = "github:NixOS/nixos-hardware";
    # Configure flakes through modules
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    # Auto-discover flake-module.nix files across the repository
    import-tree.url = "github:denful/import-tree";
    # Formatters
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs = {
        nixpkgs.follows = "nixpkgs";
      };
    };
    # Secrets
    agenix = {
      url = "github:ryantm/agenix";
      inputs = {
        nixpkgs.follows = "nixpkgs";
      };
    };
    agenix-rekey = {
      url = "github:oddlama/agenix-rekey";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-parts.follows = "flake-parts";
        treefmt-nix.follows = "treefmt-nix";
      };
    };
    age-secret-nvim = {
      url = "github:notalltim/age-secret.nvim/develop";
      flake = false;
    };

    calibre-plugins = {
      url = "github:nydragon/calibre-plugins";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hyprqt6engine = {
      url = "github:hyprwm/hyprqt6engine";
      inputs.nixpkgs.follows = "nixpkgs";
    };

  };

  outputs =
    inputs@{ flake-parts, import-tree, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      { inputs, ... }: {
        imports = [
          inputs.home-manager.flakeModules.default
          inputs.treefmt-nix.flakeModule
          inputs.agenix-rekey.flakeModule
          (import-tree.match ".*/flake-module\\.nix" ./.)
        ];

        systems = [
          # systems for which you want to build the `perSystem` attributes
          "x86_64-linux"
          # ...
        ];
        perSystem = { pkgs, ... }: {
          treefmt.programs = {
            nixf-diagnose = {
              enable = true;
              variableLookup = true;
              ignore = [
                # Experimental primop `getFlake` false-positive unknown
                # https://github.com/nix-community/nixd/issues/762
                "sema-primop-unknown"
              ];
            };
            nixfmt = {
              enable = true;
              strict = true;
            };
            deadnix.enable = true;
            statix.enable = true;
          };
          devShells.default = pkgs.mkShell { inputsFrom = [ pkgs.hello ]; };
        };
      }
    );
}
