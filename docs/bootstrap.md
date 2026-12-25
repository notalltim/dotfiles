# NixOS Host Bootstrap Runbook

This repository provides a declarative, flake-driven bootstrap pipeline for provisioning new NixOS hosts or reprovisioning existing ones with:

- **`disko` + LUKS2 (`aes-xts-plain64` 512-bit / AES-256-XTS, `sha512`, `argon2id`, 4K sectors, `bypassWorkqueues`, `allowDiscards`) + Btrfs** (`compress=zstd:1`, `noatime`, `discard=async`, `space_cache=v2`, monthly `autoScrub`) with a single FAT32 `/boot` ESP (`config/nixos/disk.nix`)
- **Opt-in Impermanence (`nix-community/impermanence` + Btrfs root rollback)** (`config/nixos/impermanence/`): rolls `@root` back to a pristine `@root-blank` snapshot on every boot while retaining 14 days of `@old_roots/` snapshots, keeping `/persist`, `/var/log`, `/nix`, and `/home` persistent (with `ephemeralHome = true` ready when you want ephemeral `/home` too)
- **Lanzaboote** auto-generated & auto-enrolled UEFI Secure Boot (`autoGenerateKeys` + `autoEnrollKeys`) + **Measured Boot** (`systemd-pcrlock`, PCRs `0, 4, 7`) (`config/nixos/secureboot.nix`)
- **TPM2 + PIN** daily disk unlock bound to the measured boot policy, plus a **standalone offline backup recovery key / password** (no YubiKey required to unlock LUKS if hardware fails)
- **`hardware.facter` (`nixos-facter`)** declarative hardware reporting
- **Post-quantum `agenix-rekey` + OpenSSH**: first-boot native hybrid PQ (`age1pq1...` / `mlkem768x25519`) host/user identity staging into `/etc/agenix/<host>.agekey` (or `/persist/etc/agenix/...`), strict PQ-only SSH KEX (`mlkem768x25519-sha256`, `sntrup761x25519-sha512`) & 256-bit ciphers

---

## Prerequisites

1. **UEFI Firmware Setup Mode:** Enter your target machine's BIOS/UEFI settings and **clear Secure Boot keys** (entering *Setup Mode*). Leave Secure Boot enabled or ready for key enrollment.
2. **TPM 2.0:** Ensure TPM 2.0 (fTPM / PTT / discrete TPM) is enabled in BIOS.
3. **YubiKey (for `agenix` host key decryption):** Have your master YubiKey handy if staging encrypted host secrets.
4. **Declarative User Login Password (optional, recommended):** To give your user account a login password automatically on Boot 1 (without being prompted during bootstrap), store a `mkpasswd -m yescrypt` hash encrypted with `agenix`:
   ```bash
   mkpasswd -m yescrypt | rage -e -R <(cat config/shared/secrets/identities/*.pub) -o users/tgallion/secrets/password.age
   # Or interactively with agenix-rekey:
   agenix edit users/tgallion/secrets/password.age   # paste output of `mkpasswd -m yescrypt`
   git add users/tgallion/secrets/password.age && agenix rekey
   ```
   *(If `users/<user>/secrets/password.age` does not exist yet, `bootstrap` will prompt to set an initial login password via `chpasswd` before rebooting, and `users/tgallion/id_ed25519.pub` is always authorized for SSH.)*

---

## Building the Custom USB Installer ISO

Build the bootable installer ISO directly from this flake:

```bash
nix build .#installer-iso
```

Flash the resulting ISO under `result/iso/*.iso` to a USB drive (for example with `dd` or `caligula`):

```bash
sudo dd if=result/iso/*.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

The custom ISO boots with:
- Flakes enabled, NetworkManager (`nmtui` / `nmcli`), and OpenSSH listening with your SSH key pre-authorized for `root`
- YubiKey PIV/FIDO2 (`pcscd` + `ccid` + `age-plugin-yubikey` + `age-plugin-fido2-hmac`)
- `bootstrap`, `disko`, `nixos-facter`, `sbctl`, `tpm2-tools`, `cryptsetup`, and `rage` pre-installed

---

## Mode A: Bootstrap from an Existing NixOS Host (`--remote`)

Works whether the target is booted into an **existing NixOS/Linux install** (`nixos-anywhere` uses `kexec`) or booted into the **custom USB installer ISO** (`nixos-anywhere` detects `VARIANT_ID=installer` and skips `kexec`).

On a local Ethernet LAN, `bootstrap` automatically:
- Discovers the target NIC's MAC address and pins its deterministic EUI-64 IPv6 link-local address (`fe80::...%<iface>`) before `kexec`, so the session survives DHCP IPv4 lease changes across `kexec` seamlessly. You can also pass an IPv6 link-local address directly (`root@fe80::...%<iface>`).
- Copies closures directly from the controller's local `/nix/store` (`--no-substitute-on-destination`) so the target doesn't re-download packages or get throttled by upstream caches. Pass `--substitute-on-destination` if deploying to a remote WAN/cloud host, or `--copy-from <store-uri>` to pull from another store (works in both `--remote` and `--local` modes).

```bash
# Reprovision an existing host (or install to a booted USB ISO)
nix run .#bootstrap -- --remote root@<target-ip-or-fe80::...%iface> <host>

# Refresh hosts/<host>/facter.json from target hardware before installing
nix run .#bootstrap -- --remote root@<target-ip> --refresh-facter <host>

# Use a custom strong backup password instead of an auto-generated recovery key
nix run .#bootstrap -- --remote root@<target-ip> --backup-password <host>
```

---

## Mode B: Standalone Install Directly from USB Boot (`--local`)

Boot the target host from the custom installer ISO, connect to the network (`nmtui` if on Wi-Fi), clone this repo, and run:

```bash
git clone <your-dotfiles-repo-url> ~/dotfiles
sudo bootstrap --local --flake ~/dotfiles <host>
```

---

## Onboarding a Brand-New Host

1. Scaffold the host directory (auto-discovered via `import-tree` using `hosts/<newhost>/flake-module.nix` — no manual registration or `hardware.nix` needed; `config/nixos/facter/` auto-wires `hosts/<newhost>/facter.json` and derives GPUs/PRIME, laptop power, Thunderbolt, NVMe, and single-disk `baseline.disk.device`):
   ```bash
   nix run .#bootstrap -- --remote root@<target-ip> --new-host <newhost>
   # Or specify explicit disk / user / desktop for multi-disk or custom hosts:
   nix run .#bootstrap -- --remote root@<target-ip> --new-host --disk /dev/disk/by-id/<id> --user tgallion --desktop hyprland <newhost>
   ```
2. Run `nix run .#bootstrap -- --remote root@<target-ip> --refresh-facter <newhost>` to capture `hosts/<newhost>/facter.json`, generate `agenix` bootstrap keys, partition, enroll the backup recovery key, and install.
   *(If decrypting with a backup YubiKey instead of the default master identity, pass `--age-identity config/shared/secrets/identities/<key>.pub`.)*

---

## First-Boot Finalization (Secure Boot + Measured Boot + TPM2 PIN)

Because PCR 4 and PCR 7 only reflect the real Secure Boot state *after* keys are enrolled and the signed UKI boots, first boot completes in two quick steps:

1. **Boot 1 (Automatic Secure Boot Key Generation & Staging):**
   - Unlock LUKS once with your temporary bootstrap passphrase.
   - Lanzaboote's `generate-sb-keys.service` creates `/var/lib/sbctl`, `prepare-sb-auto-enroll.service` writes `{PK,KEK,db}.auth` to `/boot/loader/keys/auto/`, re-signs the ESP, and **automatically reboots**.
2. **Boot 2 (Secure Boot Active -> Bind TPM2 + PIN):**
   - `systemd-boot` automatically enrolls the Secure Boot keys into UEFI NVRAM and boots NixOS with **Secure Boot enabled**.
   - Unlock LUKS once with your temporary bootstrap passphrase, log in, and run:
     ```bash
     sudo baseline-enroll-tpm --wipe-password
     ```
     *(Omit `--wipe-password` if you used `--backup-password` and want to keep your custom password slot as the backup key.)*
   - Enter your existing bootstrap passphrase when prompted, then choose your **TPM2 PIN**.
   - `baseline-enroll-tpm` verifies Secure Boot is active, refreshes `systemd-pcrlock` measurements, verifies your standalone backup recovery key is enrolled, binds TPM2 + PIN to `/var/lib/systemd/pcrlock.json`, and wipes the temporary bootstrap password slot.
3. **Boot 3+ (Normal Daily Use):**
   - Enter only your **TPM2 PIN** at boot.
   - If hardware or TPM state ever fails, unlock with the standalone recovery key stored in your offline vault.

---

## Migrating an Existing Host (`aurora` / `corona`) Before Reprovisioning

When you are ready to wipe and reprovision `aurora` or `corona` with `disko` + LUKS2 + Lanzaboote:

1. Replace the static `fileSystems` / `swapDevices` (and `boot.initrd.luks.devices` on `corona`) in `hosts/<host>/config.nix` (and `hosts/corona/hardware.nix`) with:
   ```nix
   baseline = {
     disk = {
       enable = true;
       # device is auto-detected from facter.json on single-disk hosts
       # swapSize = "16G"; # optional
     };
     secureboot.enable = true;
   };
   # Optional Lanzaboote overrides go directly on boot.lanzaboote.*:
   # boot.lanzaboote.autoEnrollKeys.includeFirmwareBuiltinKeys = true; # recommended on laptops like corona
   ```
2. Remove manual `boot.loader.systemd-boot.enable = true;` (Lanzaboote replaces it).
3. Run `nix fmt && nix flake check`, then provision using Mode A or Mode B above.

---

## Enabling Impermanence on an Existing Btrfs Host (In-Place Migration)

Hosts provisioned with `baseline.disk.enable = true` (like `corona`) can enable `baseline.impermanence.enable = true;` **without wiping the drive** by creating the Btrfs subvolumes in place from a live USB (or while booted if you stop user sessions for `/home`):

1. Boot the USB installer ISO, unlock LUKS, and mount the top-level Btrfs pool (`subvol=/`):
   ```bash
   sudo cryptsetup open /dev/disk/by-partlabel/disk-main-luks cryptroot
   sudo mkdir -p /mnt/btrfs
   sudo mount -o subvol=/ /dev/mapper/cryptroot /mnt/btrfs
   ```
2. Create `@root-blank`, `@persist`, `@log`, and `@home`, and copy existing state into them:
   ```bash
   sudo btrfs subvolume create /mnt/btrfs/@root-blank
   sudo btrfs property set -ts /mnt/btrfs/@root-blank ro true
   sudo btrfs subvolume create /mnt/btrfs/@persist
   sudo btrfs subvolume create /mnt/btrfs/@log
   sudo btrfs subvolume create /mnt/btrfs/@home

   # Move /home and /var/log contents onto their dedicated subvolumes
   sudo cp -a /mnt/btrfs/@root/home/. /mnt/btrfs/@home/
   sudo cp -a /mnt/btrfs/@root/var/log/. /mnt/btrfs/@log/

   # Copy critical state into @persist (host SSH key, machine-id, Lanzaboote keys, NM, etc.)
   sudo mkdir -p /mnt/btrfs/@persist/etc/ssh /mnt/btrfs/@persist/var/lib
   sudo cp -a /mnt/btrfs/@root/etc/machine-id /mnt/btrfs/@persist/etc/
   sudo cp -a /mnt/btrfs/@root/etc/ssh/* /mnt/btrfs/@persist/etc/ssh/
   for dir in sbctl nixos systemd NetworkManager bluetooth boltd fwupd cups colord; do
     if [ -d "/mnt/btrfs/@root/var/lib/$dir" ]; then
       sudo cp -a "/mnt/btrfs/@root/var/lib/$dir" /mnt/btrfs/@persist/var/lib/
     fi
   done
   if [ -d /mnt/btrfs/@root/etc/NetworkManager/system-connections ]; then
     sudo mkdir -p /mnt/btrfs/@persist/etc/NetworkManager
     sudo cp -a /mnt/btrfs/@root/etc/NetworkManager/system-connections /mnt/btrfs/@persist/etc/NetworkManager/
   fi
   if [ -d /mnt/btrfs/@root/etc/cups ]; then
     sudo cp -a /mnt/btrfs/@root/etc/cups /mnt/btrfs/@persist/etc/
   fi
   ```
3. Unmount (`/mnt/btrfs`) and reboot back into the host, enable `baseline.impermanence.enable = true;` in `hosts/<host>/config.nix`, and run `sudo nixos-rebuild boot --flake .#<host>` followed by a reboot!
   *(Optional later: set `baseline.impermanence.ephemeralHome = true;` and declare persisted user paths under `environment.persistence."/persist".users.<user>` or `home.persistence` to make `/home` ephemeral too.)*

---

## Automated Verification (NixOS VM Tests)

Run all end-to-end QEMU VM tests (each verifies OVMF Secure Boot auto-enrollment, `systemd-pcrlock` measured boot, staged host keys, TPM2 + PIN unlock, and dead-TPM standalone backup unlock):

```bash
# Mode A: Standalone USB boot (bootstrap --local + recovery key)
nix build -L .#checks.x86_64-linux.bootstrap-local

# Mode B1: Remote from existing NixOS -> booted USB ISO (nixos-anywhere skips kexec)
nix build -L .#checks.x86_64-linux.bootstrap-remote-usb

# Mode B2: Remote from existing NixOS -> running NixOS install (nixos-anywhere with kexec)
nix build -L .#checks.x86_64-linux.bootstrap-remote-nixos

# Mode C: Custom offline backup password (--backup-password)
nix build -L .#checks.x86_64-linux.bootstrap-backup-password

# CLI coverage: --new-host, flake nix eval introspection, nixos-facter, rage/agenix staging, safety guards, baseline-enroll-tpm
nix build -L .#checks.x86_64-linux.bootstrap-cli-coverage

# Real bootable .iso CD-ROM boot under UEFI OVMF + built-in remote reboot
nix build -L .#checks.x86_64-linux.installer-iso-boot
```
