# AGENTS.md

## Overview & Tech Stack

Personal NixOS and Home Manager dotfiles managed as a **Nix Flake** using **`flake-parts`** (`x86_64-linux`, currently tracking **`nixos-26.11`**).

- **Core stack:** NixOS, Home Manager (both integrated into NixOS and standalone via `targets.genericLinux`), `denful/import-tree`, `disko`, `impermanence`, `lanzaboote` (`v1.2.0`), `nixos-facter`
- **Desktop & Editor:** Hyprland (`configType = "lua"`, UWSM), `greetd`/`tuigreet`, `waybar`, `wleave`, `ulauncher`, `stylix` (Nightfox Base16), Neovim via `nixvim`, Fish + Kitty + Zellij + Starship
- **Secrets:** `agenix` + `agenix-rekey` (`storageMode = "derivation"`, YubiKey PIV/FIDO2-HMAC master identities)
- **Formatting & Linting:** `treefmt-nix` (`nixfmt` strict, `deadnix`, `statix`, `nixf-diagnose`)
- **Toolchains & Overlays:** `fenix` (Rust nightly), `NUR`, `spicetify-nix`, `nix-index-database`, `calibre-plugins`, `hyprqt6engine`

## Repository Structure

```text
.
├── flake.nix              # flake-parts entry point using import-tree to auto-discover **/flake-module.nix
├── default.nix            # Legacy compat shim exposing legacyPackages.${currentSystem}
├── config/
│   ├── flake-module.nix   # Auto-discovers config/{home,nixos,shared} + exports upstream-* modules
│   ├── home/              # Home Manager feature configs (hyprland, nixvim, terminal, tools, ...)
│   ├── nixos/             # NixOS system feature configs (audio, disk, facter, passthru, secureboot, ...)
│   └── shared/            # Shared NixOS/HM modules (hostspec, userspec, lib, stylix, secrets)
├── hosts/
│   ├── flake-module.nix   # Defines options.baseline.hosts, builds nixos/home configs & minimal flakeSource
│   ├── aurora/            # Desktop NixOS host (+ hosts/aurora/flake-module.nix)
│   ├── corona/            # Laptop NixOS host (+ hosts/corona/flake-module.nix, facter + disko + Lanzaboote)
│   └── piezo/             # Headless QEMU VM NixOS host (+ hosts/piezo/flake-module.nix)
├── users/
│   ├── flake-module.nix   # Wires agenix-rekey.homeConfigurations
│   └── tgallion/          # User spec, HM config, secrets (+ users/tgallion/flake-module.nix)
├── modules/               # Reusable standalone NixOS/HM modules (auto-discovered via modules/flake-module.nix)
├── overlays/              # Composed flake.overlays.default (overlays/flake-module.nix)
├── pkgs/                  # Custom packages, bootstrap CLI (+ pkgs/bootstrap/flake-module.nix), perSystem pkgs
├── installer/             # Custom USB NixOS installer ISO (installer/flake-module.nix)
├── tests/                 # NixOS VM integration tests (auto-discovered via tests/flake-module.nix, _lib.nix ignored)
└── docs/                  # Operational runbooks (docs/bootstrap.md)
```

## Project Conventions

### Flake & Module Auto-Discovery (`import-tree`)

- **`flake-module.nix` auto-discovery:** `flake.nix` uses `denful/import-tree` (`import-tree.match ".*/flake-module\\.nix" ./.`) to automatically import every `flake-module.nix` across the repository (ignoring `/_`-prefixed paths).
  - **New hosts:** Drop `hosts/<name>/flake-module.nix` setting `baseline.hosts.<name>.path = ./.;` (or run `bootstrap --new-host <name>`) — no edits to `hosts/` or `flake.nix` needed.
  - **New users:** Drop `users/<name>/flake-module.nix` exporting `flake.nixosModules.user-<name>` and `flake.homeModules.user-<name>`.
  - **New config/reusable modules & tests:** Dropping `<name>.nix` or `<name>/default.nix` into `config/{home,nixos,shared}/`, `modules/{home,nixos}/`, or `tests/` is auto-discovered by the corresponding `flake-module.nix` (prefix helper files with `_` to ignore them).
  - **Packages & overlays:** Add custom packages in `overlays/packages.nix`, overrides in `overlays/overrides.nix`, and optionally export flake `packages`/`apps` from a local `pkgs/<name>/flake-module.nix`.
- **Git tracking required:** Nix flakes only evaluate git-tracked files. Stage new files (`git add <path>`) before running any `nix` command.
- **Release-coupled inputs:** `nixpkgs`, `home-manager`, `stylix`, and `nixvim` in `flake.nix` must remain aligned to the same NixOS release branch.
- **Minimal `flakeSource`:** `hosts/flake-module.nix` constructs `specialArgs.flakeSource` via `lib.fileset.toSource` containing only `default.nix`, `flake.nix`, `flake.lock`, `overlays/`, and `pkgs/`. Because `import-tree` only loads `flake-module.nix` files present in the tree, `flakeSource` evaluates `legacyPackages` cleanly without needing any host, user, config, module, installer, or test files.

### Configuration Architecture (`baseline.*`)

- **Universal import + gating:** `hosts/flake-module.nix` imports all `flake.nixosModules` into every NixOS host and all `flake.homeModules` into every Home Manager config.
  - Feature modules define options under `options.baseline.<name>` (typically with `mkEnableOption`) and guard `config` with `mkIf cfg.enable`.
  - Host configs guard with `mkIf (config.baseline.host.name == "<host>")`.
  - User configs guard with `mkIf (config.baseline.user.name == "<user>")`.
- **NixOS ↔ Home Manager passthru (`config/nixos/passthru.nix`):**
  - Listed modules expose `baseline.<name>.{enable,users,anyEnabled,root,common}` on NixOS to propagate toggles into Home Manager and inspect whether any user enabled a feature (`anyEnabled`).
  - Use `baseline.homeCommon` to push host-level HM config down to all users, and `baseline.userCommon` to push shared `users.users.*` config (e.g. `extraGroups`).
- **Shared helpers (`config/shared/lib.nix`):** `baselineLib` is injected via `_module.args`. Use `baselineLib.mkPathReproducible` for path options and `baselineLib.hypr.*` (`mkBind`, `mkMultiBind`, `mkVar`, etc.) when writing Hyprland Lua configs (`configType = "lua"`).
- **Non-NixOS & compatibility:**
  - Guard Nix package assumptions with `config.nix.package != null` where externally managed Nix may be used.
  - Keep version-compatibility shims in `config/{home,nixos}/25-05-compat.nix`.
- **Shell scripts:** Prefer `pkgs.writeShellApplication` for non-trivial scripts (enforces `shellcheck` at build time).

### Provisioning, Disks & Secure Boot

- **Declarative hardware & disk layout (`config/nixos/facter/` + `config/nixos/disk.nix`):**
  - Every NixOS host derives hardware configuration automatically from `hosts/<host>/facter.json` (auto-wired by `config/nixos/facter/default.nix`; no `hardware.nix` files or `nixos-hardware` dependency).
  - `config/nixos/facter/` derives GPUs & hybrid NVIDIA PRIME bus IDs/offload/battery-saver specialisation/legacy_580/Intel GuC+VA-API/AMD initrd/`nvtop` (`graphics.nix`), laptop chassis (`tlp`/`libinput`/`thermald`/`automatic-timezoned`)/Thunderbolt/QMK keyboards (`peripherals.nix`), NVMe `fstrim` & single internal disk `baseline.disk.device` (`disk.nix`), and SMBIOS-matched board/firmware errata (`quirks.nix`).
  - `baseline.disk.enable = true` provisions GPT with a single FAT32 `/boot` ESP (`umask=0077`), LUKS2 (`argon2id`, `--sector-size=4096`, `bypassWorkqueues`, `allowDiscards`, `tpm2-device=auto`), and Btrfs (`compress=zstd:1`, `noatime`, `discard=async`, `space_cache=v2`, monthly `autoScrub`, `@root`, `@nix`, optional `@swap`, plus `@root-blank`/`@persist`/`@log`/`@home` when impermanence is enabled). Multi-disk hosts must set `baseline.disk.device` explicitly.
- **Impermanence (`config/nixos/impermanence/`):**
  - Opt-in via `baseline.impermanence.enable = true` (enabled on `piezo`). Uses `nix-community/impermanence` and a stage-1 `systemd` `btrfs-rollback` service to roll `@root` back to `@root-blank` on every boot while retaining 14 days of `@old_roots/` snapshots.
  - Keeps `/home` persistent on `@home` by default (`ephemeralHome = false`), with `ephemeralHome = true` provisioned when ready for ephemeral `/home`. Moves `age.identityPaths` and OpenSSH host keys onto `/persist/etc/ssh/` (`neededForBoot = true`).
- **Secure Boot & TPM2 (`config/nixos/secureboot.nix`):**
  - `baseline.secureboot.enable = true` is a single toggle that applies `mkDefault` upstream `boot.lanzaboote.*` defaults (`autoGenerateKeys`, `autoEnrollKeys`, `measuredBoot` PCRs `0, 4, 7`, `configurationLimit = 4`) and installs `baseline-enroll-tpm`.
  - Override Lanzaboote settings directly on `boot.lanzaboote.*` rather than adding wrapper options (for example, `boot.lanzaboote.measuredBoot.enable = false` on older TPM 2.0 chips lacking `TPM2_CC_PolicyAuthorizeNV` such as `corona`, which falls back to `--tpm2-pcrs=0+7` in `baseline-enroll-tpm`).
- **Bootstrap CLI & Installer ISO (`pkgs/bootstrap/`, `installer/`, `docs/bootstrap.md`):**
  - `nix run .#bootstrap -- (--remote <target> | --local) <host>` handles host scaffolding (`--new-host`), `nixos-facter` capture, `agenix rekey`/key staging, LUKS backup recovery key enrollment, and installation.
  - Remote installs automatically pin LAN targets to their MAC-derived EUI-64 `fe80::` link-local address before `kexec` (surviving DHCP IPv4 changes) and copy closures directly from the controller's local `/nix/store` by default (`--no-substitute-on-destination`).
- **Declarative user auth (`users/tgallion/user.nix`, `config/nixos/home-manager.nix`):**
  - Users can declare `passwordFile` (`users/<user>/secrets/password.age` containing a `mkpasswd -m yescrypt` hash), automatically wired to `age.secrets."user-password-<user>"` and `users.users.<user>.hashedPasswordFile`, alongside `openssh.authorizedKeys.keyFiles`.

### Secrets (`agenix` / `agenix-rekey`) & Post-Quantum Hardening

- Never commit unencrypted real secrets, private keys, or API tokens (the only committed plaintext age key is the test-only PQ key under `tests/fixtures/` used by offline VM tests).
- Store encrypted `.age` files under `users/<user>/secrets/` or `hosts/<host>/` (and public `.pub` keys alongside them).
- Master YubiKey identities are defined in `config/shared/secrets/default.nix` (referencing hybrid ML-KEM-768 PIV `tagpq` / FIDO2-HMAC `-pq` hardware identities under `config/shared/secrets/identities/`), and reusable secret generators (`hostkey` generating native `age1pq1...` keys via `rage-keygen --pq`, `password`, `ssh-key`, `github-token`, `gitlab-token`, `cachix-token`, `codeium-apikey`) live in `config/shared/secrets/generators.nix`.
- Per-host/per-user PQ agenix identities live at `/etc/agenix/<host>.agekey` (or `/persist/etc/agenix/<host>.agekey` under impermanence) and `~/.config/agenix/id_<host>.agekey`, strictly enforcing `AGE_PQC_REQUIRED=YES`.
- OpenSSH servers (`config/nixos/ssh.nix` and `installer/module.nix`) enforce PQ-only KEX (`mlkem768x25519-sha256`, `sntrup761x25519-sha512`), 256-bit AEAD ciphers, and Ed25519-only host keys; the SSH client (`config/home/ssh.nix`) prefers PQ KEX with `WarnWeakCrypto = "yes"`. LUKS2 (`config/nixos/disk.nix`) explicitly pins AES-256-XTS (`--cipher=aes-xts-plain64 --key-size=512 --hash=sha512`).
- Audit and rotate secrets via `nix run .#rotate-secrets -- status|pq-audit|auto|tokens|github|gitlab|cachix|codeium|password|ssh|hostkey` (`hostkey` supports `--local`, `--target root@<addr>`, and `--no-deploy`).

### Formatting & Static Analysis

- All Nix files must pass `treefmt-nix` checks configured in `flake.nix`:
  - `nixfmt` (`strict = true`, RFC style)
  - `deadnix` (no unused bindings/arguments)
  - `statix` (no Nix antipatterns)
  - `nixf-diagnose` (`variableLookup = true`, ignoring `sema-primop-unknown`)

## Verification & Build Commands

Run formatting and evaluation checks before finishing any change:

```bash
# Format Nix files and auto-fix deadnix/statix issues
nix fmt

# Fast formatting + static analysis check only (nixfmt, deadnix, statix, nixf-diagnose)
nix build --no-link .#checks.x86_64-linux.treefmt

# Run all flake evaluation checks, treefmt, and all 7 QEMU/KVM VM integration tests
nix flake check

# Run an individual VM test (bootstrap-local | bootstrap-impermanence | bootstrap-backup-password |
# bootstrap-remote-usb | bootstrap-remote-nixos | bootstrap-cli-coverage | installer-iso-boot)
nix build --no-link -L .#checks.x86_64-linux.bootstrap-cli-coverage

# Inspect exported flake outputs
nix flake show
```

Build and verify target configurations without activating:

```bash
# Build a NixOS host configuration (aurora | corona | piezo)
nix build .#nixosConfigurations.aurora.config.system.build.toplevel
nix build .#nixosConfigurations.corona.config.system.build.toplevel
nix build .#nixosConfigurations.piezo.config.system.build.toplevel

# Build bootstrap CLI (runs shellcheck) and custom USB installer ISO
nix build .#bootstrap
nix build .#installer-iso

# Dry-build via nixos-rebuild
nixos-rebuild dry-build --flake .#<aurora|corona|piezo>

# Build standalone Home Manager configuration
nix build .#homeConfigurations."tgallion@corona".activationPackage
```

Apply configurations or manage secrets (interactive / host-level):

```bash
# Switch NixOS system
nixos-rebuild switch --flake .#<aurora|corona|piezo>

# Switch standalone Home Manager
home-manager switch --flake .#tgallion@corona

# Rekey or generate agenix secrets (requires hardware YubiKey)
agenix rekey
agenix generate
```
