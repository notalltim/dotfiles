# shellcheck shell=bash
# Note: TEMPLATES_DIR and DEFAULT_STATE_VERSION are injected by default.nix.
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration & runtime state
# ---------------------------------------------------------------------------
MODE=""
TARGET=""
TARGET_USER="root"
TARGET_HOST=""
TARGET_DISPLAY=""
SSH_HOSTNAME_OVERRIDE=""
HOST=""
FLAKE_DIR="."
FLAKE_EXPLICIT=0
DISK_OVERRIDE=""
LUKS_DEVICE_OVERRIDE=""
DISKO_SCRIPT=""
TARGET_TOPLEVEL=""
KEXEC_TARBALL=""
SSH_IDENTITY=""
EXTRA_FILES_DIR=""
BOOTSTRAP_PASS_FILE=""
RECOVERY_KEY_OUT=""
NEW_HOST_USER="tgallion"
NEW_HOST_DESKTOP="hyprland"
REFRESH_FACTER=0
NEW_HOST=0
SKIP_SECRETS=0
SKIP_RECOVERY_KEY=0
BACKUP_PASSWORD=0
NO_PIN_LINK_LOCAL=0
SUBSTITUTE_ON_DEST=0
COPY_FROM_STORE=""
NO_REBOOT=0
ASSUME_YES=0

AGE_IDENTITIES=()
MASTER_IDENTITIES=()
USERS_LIST=()
USERS_WITHOUT_PASSWORD=()
STAGED_USERS=()
USER_PASSWORDS_DIR=""
SSH_OPTS=()
ANYWHERE_SSH_OPTS=()

WORK_DIR=""
EXTRA_FILES=""
TEMP_LUKS_KEY=""
LOCAL_LUKS_KEY_WRITTEN=0

HOSTNAME=""
DISK_ENABLED=""
DISK_DEVICE=""
LUKS_NAME=""
LUKS_PASSWORD_FILE=""
LUKS_DEVICE=""
SECUREBOOT_ENABLED=""
MEASURED_BOOT_ENABLED=""
IMPERMANENCE_ENABLED=""
PERSIST_PATH="/persist"
EPHEMERAL_HOME=""
HOST_IDENTITY_PATH=""
USER_IDENTITY_PATHS_JSON="{}"
REKEY_STORAGE_MODE=""
REKEY_CACHE_DIR=""

# ---------------------------------------------------------------------------
# Usage & CLI parsing
# ---------------------------------------------------------------------------
usage() {
  cat <<'EOF'
Usage: bootstrap (--remote <user@host> | --local) [options] <host>

Declaratively provision or reprovision a NixOS host from this flake.
Derives disk layout (including facter single-disk auto-detection), LUKS
settings, agenix bootstrap keys, and Lanzaboote Secure Boot settings directly
from nixosConfigurations.<host>.

Modes (choose one):
  --remote <user@host>          Install remotely via nixos-anywhere (works on an
                                existing NixOS/Linux host via kexec OR a booted
                                NixOS USB installer ISO)
  --local                       Install locally from a booted NixOS USB installer

Options:
  --flake <path>                Path to dotfiles flake repository (default: .)
  --store-paths <disko> <sys>   Use pre-built disko script & toplevel store paths
                                (offline/airgapped installs and VM tests)
  --kexec <path>                Custom kexec tarball path/URL for nixos-anywhere
  --ssh-identity <path>         SSH private key for --remote mode
  --age-identity <path>         Override age identity for secret decryption
                                (repeatable; defaults to flake masterIdentities)
  --extra-files-dir <path>      Additional directory to stage into target /
  --disk <path>                 Target block device (for --new-host or --store-paths)
  --luks-device <path>          Override LUKS2 partition device path
  --bootstrap-password-file <p> Read temporary/backup LUKS passphrase from file
  --recovery-key-out <path>     Save generated standalone recovery key to file
  --new-host                    Scaffold hosts/<host>/ from templates and exit
  --user <name>                 Primary user for --new-host (default: tgallion)
  --desktop <env>               Desktop env for --new-host (default: hyprland)
  --refresh-facter              (Re)generate hosts/<host>/facter.json from target
  --skip-secrets                Skip decrypting/staging agenix host & user SSH keys
  --skip-recovery-key           Skip enrolling a standalone LUKS recovery key
  --backup-password             Use the provided passphrase as the permanent
                                standalone backup password (no recovery key slot)
  --no-pin-link-local           Do not auto-promote LAN --remote targets to
                                EUI-64 fe80:: IPv6 link-local before kexec
  --substitute-on-destination   Let the target fetch packages from upstream
                                caches instead of copying from local /nix/store
  --copy-from <store-uri>       Copy/substitute closure from a specific Nix store
                                URI (e.g. ssh-ng://user@aurora or http://host:5000)
  --no-reboot                   Leave target mounted/running instead of rebooting
  --yes                         Non-interactive mode (skip confirmation prompts)
  -h, --help                    Show this help
EOF
}

require_args() {
  local needed="$1"
  local have="$2"
  local flag="$3"
  if [ "$have" -lt "$needed" ]; then
    echo "Error: Option '$flag' requires $((needed - 1)) argument(s)." >&2
    usage >&2
    exit 1
  fi
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --remote)
        require_args 2 $# "$1"
        MODE="remote"
        TARGET="$2"
        shift 2
        ;;
      --local)
        MODE="local"
        shift
        ;;
      --flake)
        require_args 2 $# "$1"
        FLAKE_DIR="$2"
        FLAKE_EXPLICIT=1
        shift 2
        ;;
      --store-paths)
        require_args 3 $# "$1"
        DISKO_SCRIPT="$2"
        TARGET_TOPLEVEL="$3"
        shift 3
        ;;
      --kexec)
        require_args 2 $# "$1"
        KEXEC_TARBALL="$2"
        shift 2
        ;;
      --ssh-identity)
        require_args 2 $# "$1"
        SSH_IDENTITY="$2"
        shift 2
        ;;
      --age-identity)
        require_args 2 $# "$1"
        AGE_IDENTITIES+=("$2")
        shift 2
        ;;
      --extra-files-dir)
        require_args 2 $# "$1"
        EXTRA_FILES_DIR="$2"
        shift 2
        ;;
      --disk)
        require_args 2 $# "$1"
        DISK_OVERRIDE="$2"
        shift 2
        ;;
      --luks-device)
        require_args 2 $# "$1"
        LUKS_DEVICE_OVERRIDE="$2"
        shift 2
        ;;
      --bootstrap-password-file)
        require_args 2 $# "$1"
        BOOTSTRAP_PASS_FILE="$2"
        shift 2
        ;;
      --recovery-key-out)
        require_args 2 $# "$1"
        RECOVERY_KEY_OUT="$2"
        shift 2
        ;;
      --new-host)
        NEW_HOST=1
        shift
        ;;
      --user)
        require_args 2 $# "$1"
        NEW_HOST_USER="$2"
        shift 2
        ;;
      --desktop)
        require_args 2 $# "$1"
        NEW_HOST_DESKTOP="$2"
        shift 2
        ;;
      --refresh-facter)
        REFRESH_FACTER=1
        shift
        ;;
      --skip-secrets)
        SKIP_SECRETS=1
        shift
        ;;
      --skip-recovery-key)
        SKIP_RECOVERY_KEY=1
        shift
        ;;
      --backup-password)
        BACKUP_PASSWORD=1
        shift
        ;;
      --no-pin-link-local)
        NO_PIN_LINK_LOCAL=1
        shift
        ;;
      --substitute-on-destination)
        SUBSTITUTE_ON_DEST=1
        shift
        ;;
      --copy-from)
        require_args 2 $# "$1"
        COPY_FROM_STORE="$2"
        shift 2
        ;;
      --no-reboot)
        NO_REBOOT=1
        shift
        ;;
      --yes)
        ASSUME_YES=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -*)
        echo "Error: Unknown option '$1'" >&2
        usage >&2
        exit 1
        ;;
      *)
        if [ -n "$HOST" ]; then
          echo "Error: Unexpected positional argument '$1' (host already set to '$HOST')." >&2
          exit 1
        fi
        HOST="$1"
        shift
        ;;
    esac
  done

  if [ -z "$MODE" ] || [ -z "$HOST" ]; then
    echo "Error: Must specify a mode (--remote or --local) and a <host> name." >&2
    usage >&2
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Helpers & cleanup
# ---------------------------------------------------------------------------
cleanup() {
  if [ "$LOCAL_LUKS_KEY_WRITTEN" -eq 1 ] && [ -n "${LUKS_PASSWORD_FILE:-}" ]; then
    rm -f "$LUKS_PASSWORD_FILE"
  fi
  if [ -n "${WORK_DIR:-}" ] && [ -d "$WORK_DIR" ]; then
    rm -rf "$WORK_DIR"
  fi
}

rebuild_ssh_opts() {
  SSH_OPTS=()
  ANYWHERE_SSH_OPTS=()
  local ssh_kex="mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org"
  local ssh_ciphers="aes256-gcm@openssh.com,chacha20-poly1305@openssh.com,aes256-ctr"
  if [ -n "$SSH_IDENTITY" ]; then
    SSH_OPTS+=(-i "$SSH_IDENTITY")
    ANYWHERE_SSH_OPTS+=(-i "$SSH_IDENTITY")
  fi
  if [ -n "$SSH_HOSTNAME_OVERRIDE" ]; then
    SSH_OPTS+=(-o "HostName=$SSH_HOSTNAME_OVERRIDE")
    ANYWHERE_SSH_OPTS+=(--ssh-option "HostName=$SSH_HOSTNAME_OVERRIDE")
  fi
  # Prefer hybrid post-quantum KEX + 256-bit ciphers (with classical fallback for
  # taking over legacy hosts before kexec). Bootstrap targets generate ephemeral
  # host keys, so match nixos-anywhere by avoiding ~/.ssh/known_hosts conflicts.
  SSH_OPTS+=(-o "KexAlgorithms=$ssh_kex" -o "Ciphers=$ssh_ciphers" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
  ANYWHERE_SSH_OPTS+=(--ssh-option "KexAlgorithms=$ssh_kex" --ssh-option "Ciphers=$ssh_ciphers" --ssh-option StrictHostKeyChecking=no --ssh-option UserKnownHostsFile=/dev/null)
}

set_remote_target_hostname() {
  local raw_host="$1"
  TARGET_HOST="$raw_host"
  TARGET_DISPLAY="${TARGET_USER}@${raw_host}"
  if [[ "$raw_host" == *:* || "$raw_host" == *%* ]]; then
    # Nix ssh-ng:// URIs reject raw IPv6/scope '%' characters, so route via an
    # OpenSSH HostName override (escaping '%' -> '%%' per ssh_config(5)).
    SSH_HOSTNAME_OVERRIDE="${raw_host//%/%%}"
    TARGET="${TARGET_USER}@bootstrap-target"
  else
    SSH_HOSTNAME_OVERRIDE=""
    TARGET="${TARGET_USER}@${raw_host}"
  fi
  rebuild_ssh_opts
}

init_remote_target() {
  if [ "$MODE" != "remote" ]; then
    rebuild_ssh_opts
    return
  fi

  local raw_host="$TARGET"
  if [[ "$TARGET" == *@* ]]; then
    TARGET_USER="${TARGET%@*}"
    raw_host="${TARGET##*@}"
  else
    TARGET_USER="root"
  fi
  # Strip optional IPv6 square brackets (e.g. root@[fe80::1%eth0])
  raw_host="${raw_host#[}"
  raw_host="${raw_host%]}"
  set_remote_target_hostname "$raw_host"
}

mac_to_eui64_fe80() {
  local mac="$1"
  local b0 b1 b2 b3 b4 b5
  IFS=':' read -r b0 b1 b2 b3 b4 b5 <<< "$mac"
  printf 'fe80::%x:%x:%x:%x\n' \
    "$(( ((0x$b0 ^ 0x02) << 8) | 0x$b1 ))" \
    "$(( (0x$b2 << 8) | 0xff ))" \
    "$(( (0xfe << 8) | 0x$b3 ))" \
    "$(( (0x$b4 << 8) | 0x$b5 ))"
}

# Before kexec, promote a same-L2 LAN target to its deterministic MAC-derived
# EUI-64 IPv6 link-local address (fe80::...%<iface>). Unlike DHCP IPv4 leases,
# EUI-64 fe80:: addresses stay identical across kexec into the installer.
pin_stable_link_local() {
  if [ "$MODE" != "remote" ] || [ "$NO_PIN_LINK_LOCAL" -eq 1 ]; then
    return
  fi

  # Already targeting an IPv6 link-local address
  if [[ "${TARGET_HOST,,}" == fe80:* ]]; then
    return
  fi

  # If target is already booted into an installer ISO/kexec, no kexec will occur
  if ssh "${SSH_OPTS[@]}" -o ConnectTimeout=10 "$TARGET" \
    "grep -q 'VARIANT_ID=installer' /etc/os-release 2>/dev/null"; then
    return
  fi

  local resolved_ip=""
  if [[ "$TARGET_HOST" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || [[ "$TARGET_HOST" == *:* ]]; then
    resolved_ip="$TARGET_HOST"
  else
    resolved_ip="$(getent ahosts "$TARGET_HOST" 2>/dev/null | awk 'NR==1 { print $1 }' || true)"
  fi
  if [ -z "$resolved_ip" ]; then
    return
  fi

  local route_out local_iface local_src
  route_out="$(ip -o route get "$resolved_ip" 2>/dev/null | head -n 1 || true)"
  # Link-local only applies to direct L2 neighbors (no 'via <gateway>')
  if [ -z "$route_out" ] || [[ "$route_out" == *" via "* ]]; then
    return
  fi
  local_iface="$(awk '{ for (i=1; i<NF; i++) if ($i=="dev") { print $(i+1); exit } }' <<< "$route_out")"
  local_src="$(awk '{ for (i=1; i<NF; i++) if ($i=="src") { print $(i+1); exit } }' <<< "$route_out")"
  if [ -z "$local_iface" ] || [ -z "$local_src" ]; then
    return
  fi

  local remote_info remote_iface remote_mac remote_wifi
  # shellcheck disable=SC2029
  remote_info="$(
    ssh "${SSH_OPTS[@]}" "$TARGET" "
      iface=\$(ip -o route get $(printf '%q' "$local_src") 2>/dev/null | awk '{ for (i=1; i<NF; i++) if (\$i==\"dev\") { print \$(i+1); exit } }')
      if [ -n \"\$iface\" ] && [ -r \"/sys/class/net/\$iface/address\" ] && [ \"\$(cat \"/sys/class/net/\$iface/type\" 2>/dev/null)\" = '1' ]; then
        mac=\$(cat \"/sys/class/net/\$iface/address\")
        wifi=0
        [ -d \"/sys/class/net/\$iface/wireless\" ] && wifi=1
        printf '%s %s %s\n' \"\$iface\" \"\$mac\" \"\$wifi\"
      fi
    " 2>/dev/null || true
  )"
  read -r remote_iface remote_mac remote_wifi <<< "$remote_info"

  if [ -z "${remote_iface:-}" ] || [ -z "${remote_mac:-}" ]; then
    return
  fi
  if [ "${remote_wifi:-0}" = "1" ]; then
    echo "[!!] Warning: target interface '$remote_iface' is Wi-Fi; kexec installers do not carry Wi-Fi credentials." >&2
    echo "     Prefer Ethernet or boot the custom USB installer ISO if kexec loses connectivity." >&2
    return
  fi

  local eui64
  eui64="$(mac_to_eui64_fe80 "$remote_mac")"

  # Ensure the EUI-64 fe80:: address is active on the target NIC right now (in case
  # NetworkManager currently uses stable-privacy link-local before kexec).
  # shellcheck disable=SC2029
  ssh "${SSH_OPTS[@]}" "$TARGET" "
    if ! ip -6 -o addr show dev $(printf '%q' "$remote_iface") scope link | grep -qi $(printf '%q' "${eui64}/"); then
      ip -6 addr add $(printf '%q' "${eui64}/64") dev $(printf '%q' "$remote_iface") nodad 2>/dev/null || true
    fi
  " >/dev/null 2>&1 || true

  local candidate="${eui64}%${local_iface}"
  local test_opts=()
  if [ -n "$SSH_IDENTITY" ]; then
    test_opts+=(-i "$SSH_IDENTITY")
  fi
  test_opts+=(
    -o "HostName=${candidate//%/%%}"
    -o StrictHostKeyChecking=no
    -o UserKnownHostsFile=/dev/null
    -o ConnectTimeout=5
    -o BatchMode=yes
  )

  if ssh "${test_opts[@]}" "${TARGET_USER}@bootstrap-target" true >/dev/null 2>&1; then
    set_remote_target_hostname "$candidate"
    echo "[ok] Pinned stable IPv6 link-local target: $candidate (survives DHCP IPv4 changes across kexec)."
  else
    echo "[..] IPv6 link-local $candidate not reachable; continuing with $TARGET_DISPLAY."
  fi
}

git_stage() {
  local path="$1"
  if git -C "$FLAKE_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$FLAKE_DIR" add "$path"
  fi
}

# ---------------------------------------------------------------------------
# Step 1: Host scaffolding (--new-host)
# ---------------------------------------------------------------------------
render_template() {
  local src="$1"
  local dst="$2"
  local disk_device_line="$3"
  local content
  content="$(<"$src")"
  content="${content//@HOST@/$HOST}"
  content="${content//@USER@/$NEW_HOST_USER}"
  content="${content//@DESKTOP@/$NEW_HOST_DESKTOP}"
  content="${content//@STATE_VERSION@/$DEFAULT_STATE_VERSION}"
  content="${content//@DISK_DEVICE_LINE@/$disk_device_line}"
  printf '%s\n' "$content" > "$dst"
}

scaffold_new_host() {
  if [ -d "$HOST_DIR" ]; then
    echo "Error: Host directory '$HOST_DIR' already exists." >&2
    exit 1
  fi

  local disk_device_line=""
  if [ -n "$DISK_OVERRIDE" ]; then
    disk_device_line=$'\n        device = "'"$DISK_OVERRIDE"'";'
  else
    disk_device_line=$'\n        # device is auto-detected from facter.json on single-disk hosts.\n        # Set explicitly for multi-disk hosts (for example "/dev/disk/by-id/...").'
  fi

  echo "[..] Scaffolding new host directory at $HOST_DIR..."
  mkdir -p "$HOST_DIR"
  cp "$TEMPLATES_DIR/default.nix" "$HOST_DIR/default.nix"
  chmod 644 "$HOST_DIR/default.nix"
  render_template "$TEMPLATES_DIR/flake-module.nix.in" "$HOST_DIR/flake-module.nix" "$disk_device_line"
  render_template "$TEMPLATES_DIR/host.nix.in" "$HOST_DIR/host.nix" "$disk_device_line"
  render_template "$TEMPLATES_DIR/config.nix.in" "$HOST_DIR/config.nix" "$disk_device_line"
  git_stage "$HOST_DIR"

  echo "[ok] Created $HOST_DIR (flake-module.nix, default.nix, host.nix, config.nix)."
  echo "     Auto-discovered by import-tree — no manual edits to hosts/ or flake.nix needed!"
  echo ""
  echo "Next step:"
  echo "  Re-run bootstrap (without --new-host) to capture hosts/$HOST/facter.json, generate agenix keys, and install."
}

# ---------------------------------------------------------------------------
# Step 2: Hardware report capture & flake introspection
# ---------------------------------------------------------------------------
capture_facter() {
  if [ "$REFRESH_FACTER" -eq 0 ] && [ -f "$HOST_DIR/facter.json" ]; then
    return
  fi
  if [ "$REFRESH_FACTER" -eq 0 ] && [ ! -d "$HOST_DIR" ]; then
    return
  fi

  echo "[..] Capturing hardware report with nixos-facter -> hosts/$HOST/facter.json..."
  mkdir -p "$HOST_DIR"
  local tmp_facter="$WORK_DIR/facter.json"

  if [ "$MODE" = "local" ]; then
    nixos-facter -o "$tmp_facter"
  elif ssh "${SSH_OPTS[@]}" "$TARGET" "command -v nixos-facter >/dev/null 2>&1"; then
    ssh "${SSH_OPTS[@]}" "$TARGET" "nixos-facter" > "$tmp_facter"
  else
    if ssh "${SSH_OPTS[@]}" "$TARGET" "command -v nix >/dev/null 2>&1"; then
      echo "[..] Copying nixos-facter to $TARGET_DISPLAY to capture facter.json without kexec..."
      local facter_bin facter_pkg
      facter_bin="$(command -v nixos-facter)"
      facter_pkg="$(dirname "$(dirname "$facter_bin")")"
      if NIX_SSHOPTS="${SSH_OPTS[*]}" nix copy --no-check-sigs --to "ssh://$TARGET" "$facter_pkg" >/dev/null 2>&1; then
        # shellcheck disable=SC2029
        ssh "${SSH_OPTS[@]}" "$TARGET" "$(printf '%q' "$facter_bin")" > "$tmp_facter" || rm -f "$tmp_facter"
        if [ -s "$tmp_facter" ] && ! jq -e . "$tmp_facter" >/dev/null 2>&1; then
          rm -f "$tmp_facter"
        fi
      fi
    fi

    if [ ! -s "$tmp_facter" ]; then
      echo "[..] nixos-facter not on target yet; running kexec phase first to capture facter.json..."
      local dummy_sys="$WORK_DIR/dummy-system"
      mkdir -p "$dummy_sys"
      printf '%s\n' "$(uname -m)-linux" > "$dummy_sys/system"
      local kexec_facter_args=(
        "${ANYWHERE_SSH_OPTS[@]}"
        --phases kexec
        --generate-hardware-config nixos-facter "$tmp_facter"
        --store-paths "$dummy_sys" "$dummy_sys"
        --no-substitute-on-destination
      )
      if [ -n "$KEXEC_TARBALL" ]; then
        kexec_facter_args+=(--kexec "$KEXEC_TARBALL")
      fi
      nixos-anywhere "${kexec_facter_args[@]}" --target-host "$TARGET"
    fi
  fi

  if [ ! -s "$tmp_facter" ]; then
    echo "Error: nixos-facter produced an empty hardware report." >&2
    exit 1
  fi

  mv "$tmp_facter" "$HOST_DIR/facter.json"
  git_stage "$HOST_DIR/facter.json"
  echo "[ok] Captured and staged hosts/$HOST/facter.json."
}

load_store_path_defaults() {
  HOSTNAME="$HOST"
  DISK_ENABLED="true"
  DISK_DEVICE="${DISK_OVERRIDE:-/dev/vdb}"
  LUKS_NAME="cryptroot"
  LUKS_PASSWORD_FILE="/tmp/disko-luks.key"
  LUKS_DEVICE="${LUKS_DEVICE_OVERRIDE:-/dev/disk/by-partlabel/disk-main-luks}"
  SECUREBOOT_ENABLED="true"
  MEASURED_BOOT_ENABLED="true"
  IMPERMANENCE_ENABLED="false"
  PERSIST_PATH="/persist"
  EPHEMERAL_HOME="false"
  HOST_IDENTITY_PATH=""
  USER_IDENTITY_PATHS_JSON="{}"
  REKEY_STORAGE_MODE=""
  REKEY_CACHE_DIR=""
  MASTER_IDENTITIES=()
  USERS_LIST=()
  USERS_WITHOUT_PASSWORD=()
}

introspect_flake() {
  if [ -n "$DISK_OVERRIDE" ]; then
    echo "Error: --disk cannot override baseline.disk.device in flake mode." >&2
    echo "Single-disk hosts are auto-detected from hosts/$HOST/facter.json; for multi-disk hosts, set baseline.disk.device in hosts/$HOST/config.nix." >&2
    exit 1
  fi

  capture_facter

  echo "[..] Introspecting nixosConfigurations.$HOST from $FLAKE_DIR..."
  local meta_json
  # shellcheck disable=SC2016
  meta_json="$(
    nix eval --json \
      --apply 'sys:
        let
          cfg = sys.config;
          opts = sys.options;
          hasStorageMode = (opts.age.rekey.storageMode.highestPrio or 1000) < 1000;
          storageMode = if hasStorageMode then cfg.age.rekey.storageMode else null;
        in {
        hostname = cfg.baseline.host.hostname;
        diskEnabled = cfg.baseline.disk.enable;
        diskDevice = if cfg.baseline.disk.enable then cfg.baseline.disk.device else null;
        luksName = cfg.baseline.disk.luksName;
        luksPasswordFile = cfg.baseline.disk.luksPasswordFile;
        luksDevice =
          if cfg.baseline.disk.enable
          then cfg.boot.initrd.luks.devices.${cfg.baseline.disk.luksName}.device or null
          else null;
        securebootEnabled = cfg.baseline.secureboot.enable || cfg.boot.lanzaboote.enable;
        measuredBootEnabled = cfg.boot.lanzaboote.measuredBoot.enable or false;
        impermanenceEnabled = cfg.baseline.impermanence.enable or false;
        persistPath = cfg.baseline.impermanence.persistPath or "/persist";
        ephemeralHome = cfg.baseline.impermanence.ephemeralHome or false;
        facterEnabled = cfg.hardware.facter.enable;
        hostIdentityPath =
          if cfg.age.identityPaths != [ ]
          then builtins.head cfg.age.identityPaths
          else null;
        userIdentityPaths = builtins.listToAttrs (
          map (
            u:
            let
              hmUser = cfg.home-manager.users.${u} or { };
              ids = hmUser.age.identityPaths or [ ];
            in
            {
              name = u;
              value =
                if ids != [ ]
                then builtins.head ids
                else "/home/${u}/.config/agenix/id_${cfg.baseline.host.hostname}.agekey";
            }
          ) (builtins.attrNames (cfg.baseline.host.users or { }))
        );
        rekeyStorageMode = storageMode;
        rekeyCacheDir =
          if storageMode == "derivation"
          then cfg.age.rekey.cacheDir or null
          else null;
        masterIdentities = map (m: toString m.identity) (cfg.age.rekey.masterIdentities or [ ]);
        users = builtins.attrNames (cfg.baseline.host.users or { });
        usersWithoutPassword = builtins.filter (
          u:
          let
            uc = cfg.users.users.${u} or { };
          in
          (uc.password or null) == null
          && (uc.initialPassword or null) == null
          && (uc.hashedPassword or null) == null
          && (uc.initialHashedPassword or null) == null
          && (uc.hashedPasswordFile or null) == null
        ) (builtins.attrNames (cfg.baseline.host.users or { }));
      }' \
      "$FLAKE_DIR#nixosConfigurations.$HOST"
  )"

  HOSTNAME="$(jq -r '.hostname' <<< "$meta_json")"
  DISK_ENABLED="$(jq -r '.diskEnabled' <<< "$meta_json")"
  DISK_DEVICE="$(jq -r '.diskDevice // ""' <<< "$meta_json")"
  LUKS_NAME="$(jq -r '.luksName' <<< "$meta_json")"
  LUKS_PASSWORD_FILE="$(jq -r '.luksPasswordFile' <<< "$meta_json")"
  LUKS_DEVICE="$(jq -r '.luksDevice // ""' <<< "$meta_json")"
  SECUREBOOT_ENABLED="$(jq -r '.securebootEnabled' <<< "$meta_json")"
  MEASURED_BOOT_ENABLED="$(jq -r '.measuredBootEnabled' <<< "$meta_json")"
  IMPERMANENCE_ENABLED="$(jq -r '.impermanenceEnabled' <<< "$meta_json")"
  PERSIST_PATH="$(jq -r '.persistPath // "/persist"' <<< "$meta_json")"
  EPHEMERAL_HOME="$(jq -r '.ephemeralHome' <<< "$meta_json")"
  HOST_IDENTITY_PATH="$(jq -r '.hostIdentityPath // ""' <<< "$meta_json")"
  USER_IDENTITY_PATHS_JSON="$(jq -c '.userIdentityPaths // {}' <<< "$meta_json")"
  REKEY_STORAGE_MODE="$(jq -r '.rekeyStorageMode // ""' <<< "$meta_json")"
  REKEY_CACHE_DIR="$(jq -r '.rekeyCacheDir // ""' <<< "$meta_json")"
  mapfile -t MASTER_IDENTITIES < <(jq -r '.masterIdentities[]' <<< "$meta_json")
  mapfile -t USERS_LIST < <(jq -r '.users[]' <<< "$meta_json")
  mapfile -t USERS_WITHOUT_PASSWORD < <(jq -r '.usersWithoutPassword[]' <<< "$meta_json")

  if [ -n "$LUKS_DEVICE_OVERRIDE" ]; then
    LUKS_DEVICE="$LUKS_DEVICE_OVERRIDE"
  fi
}

print_plan() {
  echo "=== Bootstrap Plan ==="
  echo "  Host:        $HOST (hostname: $HOSTNAME)"
  echo "  Mode:        $MODE${TARGET_DISPLAY:+ -> $TARGET_DISPLAY}"
  echo "  Disko/LUKS:  $DISK_ENABLED (device: ${DISK_DEVICE:-n/a}, luks: ${LUKS_DEVICE:-n/a})"
  if [ "$SECUREBOOT_ENABLED" = "true" ]; then
    if [ "$MEASURED_BOOT_ENABLED" = "true" ]; then
      echo "  Secure Boot: enabled (Lanzaboote autoGenerateKeys + autoEnrollKeys + measuredBoot)"
    else
      echo "  Secure Boot: enabled (Lanzaboote autoGenerateKeys + autoEnrollKeys; PCR 0+7 TPM2)"
    fi
  else
    echo "  Secure Boot: disabled"
  fi
  if [ "$IMPERMANENCE_ENABLED" = "true" ]; then
    if [ "$EPHEMERAL_HOME" = "true" ]; then
      echo "  Impermanence: enabled (persist: $PERSIST_PATH, home: ephemeral)"
    else
      echo "  Impermanence: enabled (persist: $PERSIST_PATH, home: persistent @home)"
    fi
  fi
  if [ "$MODE" = "remote" ]; then
    if [ "$SUBSTITUTE_ON_DEST" -eq 1 ]; then
      echo "  Closures:    substitute on target from upstream caches${COPY_FROM_STORE:+ (from: $COPY_FROM_STORE)}"
    else
      echo "  Closures:    copy directly from ${COPY_FROM_STORE:-local /nix/store} (--no-substitute-on-destination)"
    fi
  elif [ -n "$COPY_FROM_STORE" ]; then
    echo "  Closures:    extra substituter $COPY_FROM_STORE"
  fi
  echo "======================"
}

# ---------------------------------------------------------------------------
# Step 3: Secret staging & LUKS passphrase preparation
# ---------------------------------------------------------------------------
stage_agenix_keys() {
  if [ "$SKIP_SECRETS" -eq 1 ] || [ -z "$HOST_IDENTITY_PATH" ]; then
    return
  fi

  local host_key_age="$HOST_DIR/$HOSTNAME.age"
  local host_key_pub="$HOST_DIR/$HOSTNAME.pub"

  local generated=0
  if [ ! -f "$host_key_age" ]; then
    echo "[..] Generating agenix bootstrap keys for $HOST (touch YubiKey if prompted)..."
    (cd "$FLAKE_DIR" && AGE_PQC_REQUIRED=YES agenix generate --tags "bootstrap-$HOSTNAME")
    git_stage "$HOST_DIR"
    generated=1
  fi

  # When storageMode = "derivation" (ephemeral /tmp/agenix-rekey/<host> cache) or
  # after generating new keys, ensure rekeyed secrets are populated before building
  # nixosConfigurations.<host>. `agenix rekey` is incremental and skips already-built secrets.
  if [ "$generated" -eq 1 ] || { [ "$REKEY_STORAGE_MODE" = "derivation" ] && [ -z "$TARGET_TOPLEVEL" ]; }; then
    echo "[..] Ensuring agenix-rekey secrets are populated in ${REKEY_CACHE_DIR:-cacheDir} (touch YubiKey if prompted)..."
    (cd "$FLAKE_DIR" && AGE_PQC_REQUIRED=YES agenix rekey)
    git_stage "$HOST_DIR"
  fi

  local rage_id_args=()
  local id
  if [ "${#AGE_IDENTITIES[@]}" -gt 0 ]; then
    for id in "${AGE_IDENTITIES[@]}"; do
      rage_id_args+=(-i "$id")
    done
  else
    for id in "${MASTER_IDENTITIES[@]}"; do
      rage_id_args+=(-i "$id")
    done
  fi

  if [ -f "$host_key_age" ] && [ "${#rage_id_args[@]}" -gt 0 ]; then
    local dest_priv="$EXTRA_FILES/${HOST_IDENTITY_PATH#/}"
    local dest_dir
    dest_dir="$(dirname "$dest_priv")"
    mkdir -p "$dest_dir"
    if [ "$(basename "$dest_dir")" = "agenix" ]; then
      chmod 700 "$dest_dir"
    fi
    echo "[..] Decrypting host identity $host_key_age -> $HOST_IDENTITY_PATH (touch YubiKey if prompted)..."
    (umask 077 && AGE_PQC_REQUIRED=YES rage -d "${rage_id_args[@]}" "$host_key_age" > "$dest_priv")
    if [ -f "$host_key_pub" ]; then
      install -m 644 "$host_key_pub" "$dest_priv.pub"
    fi
    echo "[ok] Staged host identity key for first-boot agenix decryption."
  else
    echo "[!!] Skipping host key staging ($host_key_age or age identity not found)."
  fi

  local u user_key_age user_key_pub user_id_path user_id_dir user_dest user_dest_dir
  for u in "${USERS_LIST[@]}"; do
    user_key_age="$HOST_DIR/$u.age"
    user_key_pub="$HOST_DIR/$u.pub"
    if [ -f "$user_key_age" ] && [ "${#rage_id_args[@]}" -gt 0 ]; then
      user_id_path="$(jq -r --arg u "$u" '.[$u] // ""' <<< "$USER_IDENTITY_PATHS_JSON")"
      if [ -z "$user_id_path" ]; then
        user_id_path="/home/$u/.config/agenix/id_$HOSTNAME.agekey"
      fi
      if [ "$IMPERMANENCE_ENABLED" = "true" ] && [ "$EPHEMERAL_HOME" = "true" ] && [[ "$user_id_path" == /home/* ]]; then
        user_id_path="${PERSIST_PATH}${user_id_path}"
      fi
      user_id_dir="$(dirname "$user_id_path")"
      user_dest="$EXTRA_FILES/${user_id_path#/}"
      user_dest_dir="$(dirname "$user_dest")"
      mkdir -p "$user_dest_dir"
      chmod 700 "$user_dest_dir"
      echo "[..] Decrypting user identity $user_key_age -> $user_id_path..."
      (umask 077 && AGE_PQC_REQUIRED=YES rage -d "${rage_id_args[@]}" "$user_key_age" > "$user_dest")
      if [ -f "$user_key_pub" ]; then
        install -m 644 "$user_key_pub" "$user_dest.pub"
      fi
      STAGED_USERS+=("$u:$user_id_dir")
      echo "[ok] Staged user identity key for $u."
    fi
  done
}

prepare_luks_passphrase() {
  if [ "$DISK_ENABLED" != "true" ]; then
    return
  fi

  if [ -n "$BOOTSTRAP_PASS_FILE" ]; then
    (umask 077 && tr -d '\r\n' < "$BOOTSTRAP_PASS_FILE" > "$TEMP_LUKS_KEY")
  elif [ "$BACKUP_PASSWORD" -eq 1 ]; then
    local p1 p2
    echo ""
    read -r -s -p "Enter standalone backup LUKS passphrase (store offline in a secure vault): " p1
    echo ""
    read -r -s -p "Confirm standalone backup LUKS passphrase: " p2
    echo ""
    if [ -z "$p1" ] || [ "$p1" != "$p2" ]; then
      echo "Error: Passphrases did not match or were empty." >&2
      exit 1
    fi
    (umask 077 && printf '%s' "$p1" > "$TEMP_LUKS_KEY")
    unset p1 p2
  else
    local boot_pass
    echo ""
    echo "Enter a temporary one-time bootstrap passphrase for Boot 1 & Boot 2"
    echo "(or press Enter to auto-generate a short random one; it will be wiped"
    echo "after TPM2 + PIN enrollment via 'sudo baseline-enroll-tpm --wipe-password'):"
    read -r -s -p "Temporary bootstrap passphrase: " boot_pass
    echo ""
    if [ -z "$boot_pass" ]; then
      boot_pass="$(openssl rand -hex 6)"
      echo "[!!] Generated temporary bootstrap passphrase: $boot_pass"
      echo "     Keep this handy for the first two boots until TPM2 PIN enrollment completes."
    fi
    (umask 077 && printf '%s' "$boot_pass" > "$TEMP_LUKS_KEY")
    unset boot_pass
  fi
}

prepare_user_passwords() {
  if [ "${#USERS_WITHOUT_PASSWORD[@]}" -eq 0 ]; then
    return
  fi

  if [ "$ASSUME_YES" -eq 1 ]; then
    echo "[!!] Warning: user(s) have no declarative password configured: ${USERS_WITHOUT_PASSWORD[*]}" >&2
    echo "     Skipping interactive password prompt (--yes); set users/<user>/secrets/password.age for unattended logins." >&2
    return
  fi

  USER_PASSWORDS_DIR="$WORK_DIR/user-passwords"
  mkdir -p "$USER_PASSWORDS_DIR"
  chmod 700 "$USER_PASSWORDS_DIR"

  local u p1 p2
  for u in "${USERS_WITHOUT_PASSWORD[@]}"; do
    echo ""
    echo "[!!] User '$u' has no declarative password configured (for example users/$u/secrets/password.age)."
    read -r -s -p "Enter initial login password for '$u' (or press Enter to skip): " p1
    echo ""
    if [ -z "$p1" ]; then
      echo "[..] Skipping login password for '$u'."
      continue
    fi
    read -r -s -p "Confirm initial login password for '$u': " p2
    echo ""
    if [ "$p1" != "$p2" ]; then
      echo "Error: Passwords for '$u' did not match." >&2
      exit 1
    fi
    (umask 077 && printf '%s:%s\n' "$u" "$p1" > "$USER_PASSWORDS_DIR/$u")
    unset p1 p2
  done
}

record_recovery_key() {
  local key="$1"
  if [ -n "$RECOVERY_KEY_OUT" ]; then
    (umask 077 && printf '%s\n' "$key" > "$RECOVERY_KEY_OUT")
    echo "[ok] Saved standalone backup recovery key to $RECOVERY_KEY_OUT."
  fi
  echo ""
  echo "========================================================================"
  echo "  STANDALONE LUKS BACKUP RECOVERY KEY (STORE SECURELY OFFLINE!)"
  echo "========================================================================"
  echo ""
  echo "  Host: $HOST"
  echo "  Key:  $key"
  echo ""
  echo "  This key unlocks your disk even if your TPM, motherboard, or YubiKey"
  echo "  fails. Save it in your password manager / physical safe now."
  echo "========================================================================"
  echo ""
  if [ "$ASSUME_YES" -eq 0 ]; then
    read -r -p "Press Enter once you have safely recorded the recovery key..." _
  fi
}

# ---------------------------------------------------------------------------
# Step 4: Post-install cleanup (clear premature installer pcrlock policy)
# ---------------------------------------------------------------------------
PCRLOCK_CLEANUP_CMD='
if [ -e /dev/tpmrm0 ] || [ -e /dev/tpm0 ]; then
  if [ -x /mnt/nix/var/nix/profiles/system/systemd/lib/systemd/systemd-pcrlock ]; then
    nixos-enter --root /mnt -- /nix/var/nix/profiles/system/systemd/lib/systemd/systemd-pcrlock remove-policy || \
      echo "[!!] Warning: systemd-pcrlock remove-policy returned non-zero." >&2
  fi
fi
rm -f /mnt/var/lib/systemd/pcrlock.json /mnt/boot/loader/credentials/pcrlock.*.cred
'

# ---------------------------------------------------------------------------
# Step 5a: Remote installation (--remote via nixos-anywhere)
# ---------------------------------------------------------------------------
run_remote_install() {
  local anywhere_args=(
    "${ANYWHERE_SSH_OPTS[@]}"
    --extra-files "$EXTRA_FILES"
    --phases "kexec,disko,install"
  )

  if [ -n "$DISKO_SCRIPT" ] && [ -n "$TARGET_TOPLEVEL" ]; then
    anywhere_args+=(--store-paths "$DISKO_SCRIPT" "$TARGET_TOPLEVEL")
  else
    anywhere_args+=(--flake "$FLAKE_DIR#$HOST")
  fi

  if [ "$SUBSTITUTE_ON_DEST" -eq 0 ] || { [ -n "$DISKO_SCRIPT" ] && [ -n "$TARGET_TOPLEVEL" ]; }; then
    anywhere_args+=(--no-substitute-on-destination)
  fi

  if [ -n "$COPY_FROM_STORE" ]; then
    anywhere_args+=(--from "$COPY_FROM_STORE")
  fi

  if [ -n "$KEXEC_TARBALL" ]; then
    anywhere_args+=(--kexec "$KEXEC_TARBALL")
  fi

  if [ "$DISK_ENABLED" = "true" ]; then
    anywhere_args+=(--disk-encryption-keys "$LUKS_PASSWORD_FILE" "$TEMP_LUKS_KEY")
  fi

  echo "[..] Running nixos-anywhere against $TARGET_DISPLAY..."
  nixos-anywhere "${anywhere_args[@]}" --target-host "$TARGET"

  # After nixos-anywhere (kexec or installer ISO), root@ is authorized on the installer.
  local remote_root="root@${TARGET#*@}"

  local entry u user_dir user_parent
  for entry in "${STAGED_USERS[@]}"; do
    u="${entry%%:*}"
    user_dir="${entry#*:}"
    user_parent="$(dirname "$user_dir")"
    # shellcheck disable=SC2029
    ssh "${SSH_OPTS[@]}" "$remote_root" \
      "nixos-enter --root /mnt -- sh -c '
        chown -R \"\$1:\" \"\$2\" 2>/dev/null || true
        if [ \"\$(basename \"\$3\")\" = \".config\" ]; then
          chown \"\$1:\" \"\$3\" 2>/dev/null || true
        fi
      ' _ $(printf '%q' "$u") $(printf '%q' "$user_dir") $(printf '%q' "$user_parent")"
  done

  if [ -n "$USER_PASSWORDS_DIR" ] && [ -d "$USER_PASSWORDS_DIR" ]; then
    local pw_file
    for pw_file in "$USER_PASSWORDS_DIR"/*; do
      [ -f "$pw_file" ] || continue
      u="$(basename "$pw_file")"
      echo "[..] Setting initial login password for '$u' on $TARGET_DISPLAY..."
      ssh "${SSH_OPTS[@]}" "$remote_root" "nixos-enter --root /mnt -- chpasswd" < "$pw_file"
    done
  fi

  if [ "$MEASURED_BOOT_ENABLED" = "true" ]; then
    echo "[..] Clearing premature installer pcrlock policy on $TARGET_DISPLAY..."
    # shellcheck disable=SC2029
    ssh "${SSH_OPTS[@]}" "$remote_root" "$PCRLOCK_CLEANUP_CMD"
  fi

  if [ "$DISK_ENABLED" = "true" ] && [ "$SKIP_RECOVERY_KEY" -eq 0 ] && [ "$BACKUP_PASSWORD" -eq 0 ]; then
    echo "[..] Enrolling standalone LUKS backup recovery key on $TARGET_DISPLAY ($LUKS_DEVICE)..."
    # shellcheck disable=SC2016
    local remote_enroll_cmd='set -euo pipefail; cred_dir=$(mktemp -d); trap "rm -rf $cred_dir" EXIT; chmod 700 "$cred_dir"; (umask 077 && cat > "$cred_dir/cryptenroll.passphrase"); CREDENTIALS_DIRECTORY="$cred_dir" systemd-cryptenroll --recovery-key "$1"'
    local recovery_key
    # shellcheck disable=SC2029
    recovery_key="$(
      ssh "${SSH_OPTS[@]}" "$remote_root" \
        "bash -c $(printf '%q' "$remote_enroll_cmd") -- $(printf '%q' "$LUKS_DEVICE")" \
        < "$TEMP_LUKS_KEY"
    )"
    record_recovery_key "$recovery_key"
  fi

  if [ "$DISK_ENABLED" = "true" ]; then
    # shellcheck disable=SC2029
    ssh "${SSH_OPTS[@]}" "$remote_root" "rm -f $(printf '%q' "$LUKS_PASSWORD_FILE")" || true
  fi

  if [ "$NO_REBOOT" -eq 0 ]; then
    echo "[..] Unmounting /mnt and rebooting $TARGET_DISPLAY..."
    ssh "${SSH_OPTS[@]}" "$remote_root" \
      'umount -R /mnt 2>/dev/null || true; sync; setsid sh -c "sleep 1 && reboot" >/dev/null 2>&1 </dev/null &' || true
  fi
}

# ---------------------------------------------------------------------------
# Step 5b: Local installation (--local from USB installer ISO)
# ---------------------------------------------------------------------------
run_local_install() {
  if [ "$EUID" -ne 0 ]; then
    echo "Error: --local mode must be run as root." >&2
    exit 1
  fi

  if [ "$DISK_ENABLED" = "true" ]; then
    if [ "$ASSUME_YES" -eq 0 ]; then
      local confirm
      echo ""
      echo "[!!] WARNING: About to DESTROY and REPARTITION $DISK_DEVICE for host '$HOST'!"
      read -r -p "Type '$HOST' to confirm: " confirm
      if [ "$confirm" != "$HOST" ]; then
        echo "Aborted."
        exit 1
      fi
    fi

    install -m 600 "$TEMP_LUKS_KEY" "$LUKS_PASSWORD_FILE"
    LOCAL_LUKS_KEY_WRITTEN=1

    echo "[..] Partitioning and formatting $DISK_DEVICE with disko..."
    if [ -n "$DISKO_SCRIPT" ]; then
      "$DISKO_SCRIPT"
    else
      local disko_extra_args=()
      if [ -n "$COPY_FROM_STORE" ]; then
        disko_extra_args+=(--option extra-substituters "$COPY_FROM_STORE" --option require-sigs false)
      fi
      disko --mode destroy,format,mount --flake "$FLAKE_DIR#$HOST" "${disko_extra_args[@]}"
    fi
  fi

  if [ -d "$EXTRA_FILES" ] && [ -n "$(ls -A "$EXTRA_FILES")" ]; then
    echo "[..] Copying staged bootstrap files into /mnt..."
    cp -a "$EXTRA_FILES"/. /mnt/
  fi

  if [ "$DISK_ENABLED" = "true" ] && [ "$SKIP_RECOVERY_KEY" -eq 0 ] && [ "$BACKUP_PASSWORD" -eq 0 ]; then
    echo "[..] Enrolling standalone LUKS backup recovery key on $LUKS_DEVICE..."
    local cred_dir="$WORK_DIR/creds"
    mkdir -p "$cred_dir"
    chmod 700 "$cred_dir"
    install -m 600 "$TEMP_LUKS_KEY" "$cred_dir/cryptenroll.passphrase"
    local recovery_key
    recovery_key="$(
      CREDENTIALS_DIRECTORY="$cred_dir" systemd-cryptenroll --recovery-key "$LUKS_DEVICE"
    )"
    record_recovery_key "$recovery_key"
  fi

  echo "[..] Installing NixOS into /mnt..."
  if [ -n "$TARGET_TOPLEVEL" ]; then
    nixos-install --no-root-passwd --no-channel-copy --system "$TARGET_TOPLEVEL"
  else
    local install_extra_args=()
    if [ -n "$COPY_FROM_STORE" ]; then
      install_extra_args+=(--option extra-substituters "$COPY_FROM_STORE" --option require-sigs false)
    fi
    nixos-install --flake "$FLAKE_DIR#$HOST" --no-root-passwd "${install_extra_args[@]}"
  fi

  local entry u user_dir user_parent
  for entry in "${STAGED_USERS[@]}"; do
    u="${entry%%:*}"
    user_dir="${entry#*:}"
    user_parent="$(dirname "$user_dir")"
    nixos-enter --root /mnt -- chown -R "$u:" "$user_dir" 2>/dev/null || true
    if [ "$(basename "$user_parent")" = ".config" ]; then
      nixos-enter --root /mnt -- chown "$u:" "$user_parent" 2>/dev/null || true
    fi
  done

  if [ -n "$USER_PASSWORDS_DIR" ] && [ -d "$USER_PASSWORDS_DIR" ]; then
    local pw_file
    for pw_file in "$USER_PASSWORDS_DIR"/*; do
      [ -f "$pw_file" ] || continue
      u="$(basename "$pw_file")"
      echo "[..] Setting initial login password for '$u'..."
      nixos-enter --root /mnt -- chpasswd < "$pw_file"
    done
  fi

  if [ "$MEASURED_BOOT_ENABLED" = "true" ]; then
    echo "[..] Clearing premature installer pcrlock policy so first Secure Boot initializes cleanly..."
    bash -c "$PCRLOCK_CLEANUP_CMD"
  fi

  if [ "$LOCAL_LUKS_KEY_WRITTEN" -eq 1 ]; then
    rm -f "$LUKS_PASSWORD_FILE"
    LOCAL_LUKS_KEY_WRITTEN=0
  fi

  if [ "$NO_REBOOT" -eq 0 ]; then
    echo "[..] Unmounting /mnt and closing LUKS..."
    umount -R /mnt
    if [ "$DISK_ENABLED" = "true" ]; then
      cryptsetup close "$LUKS_NAME" || true
    fi
    sync
    if [ "$ASSUME_YES" -eq 0 ]; then
      echo "[ok] Installation complete! Remove the USB drive and press Enter to reboot."
      read -r _
    fi
    reboot
  fi
}

print_next_steps() {
  echo ""
  echo "=== Bootstrap Complete for $HOST ==="
  echo "First-boot sequence:"
  echo "  1. Boot 1: Unlock LUKS with your bootstrap passphrase."
  echo "     Lanzaboote generates /var/lib/sbctl keys, stages auto-enrollment, and reboots."
  echo "  2. Boot 2: UEFI Secure Boot is now ACTIVE. Unlock LUKS once more and run:"
  if [ "$BACKUP_PASSWORD" -eq 1 ]; then
    echo "       sudo baseline-enroll-tpm"
    echo "     (Keeps your standalone backup password slot + adds TPM2 + PIN unlock.)"
  else
    echo "       sudo baseline-enroll-tpm --wipe-password"
    echo "     (Binds TPM2 + PIN to measured boot pcrlock and wipes the temporary passphrase.)"
  fi
  echo "  3. Boot 3+: Daily unlock uses only your TPM2 PIN."
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------
main() {
  parse_args "$@"
  init_remote_target

  FLAKE_DIR="$(realpath "$FLAKE_DIR")"
  HOST_DIR="$FLAKE_DIR/hosts/$HOST"

  if [ "$NEW_HOST" -eq 1 ]; then
    scaffold_new_host
    exit 0
  fi

  WORK_DIR="$(mktemp -d)"
  chmod 700 "$WORK_DIR"
  EXTRA_FILES="$WORK_DIR/extra-files"
  TEMP_LUKS_KEY="$WORK_DIR/disko-luks.key"
  mkdir -p "$EXTRA_FILES"
  trap cleanup EXIT

  if [ "$MODE" = "remote" ]; then
    pin_stable_link_local
  fi

  if [ "$FLAKE_EXPLICIT" -eq 0 ] && [ -n "$DISKO_SCRIPT" ] && [ -n "$TARGET_TOPLEVEL" ]; then
    load_store_path_defaults
  else
    introspect_flake
  fi

  print_plan

  if [ -n "$EXTRA_FILES_DIR" ]; then
    cp -a "$EXTRA_FILES_DIR"/. "$EXTRA_FILES"/
  fi

  stage_agenix_keys
  prepare_luks_passphrase
  prepare_user_passwords

  if [ "$MODE" = "remote" ]; then
    run_remote_install
  else
    run_local_install
  fi

  print_next_steps
}

main "$@"
