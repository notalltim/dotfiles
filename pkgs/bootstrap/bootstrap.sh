# shellcheck shell=bash
# Note: TEMPLATES_DIR and DEFAULT_STATE_VERSION are injected by default.nix.
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration & runtime state
# ---------------------------------------------------------------------------
MODE=""
TARGET=""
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
NO_REBOOT=0
ASSUME_YES=0

AGE_IDENTITIES=()
MASTER_IDENTITIES=()
USERS_LIST=()
STAGED_USERS=()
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
HOST_IDENTITY_PATH=""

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

init_ssh_opts() {
  if [ -n "$SSH_IDENTITY" ]; then
    SSH_OPTS+=(-i "$SSH_IDENTITY")
    ANYWHERE_SSH_OPTS+=(-i "$SSH_IDENTITY")
  fi
  if [ "$ASSUME_YES" -eq 1 ]; then
    SSH_OPTS+=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
    ANYWHERE_SSH_OPTS+=(--ssh-option StrictHostKeyChecking=no --ssh-option UserKnownHostsFile=/dev/null)
  else
    SSH_OPTS+=(-o StrictHostKeyChecking=accept-new)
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
  if [ "$REFRESH_FACTER" -eq 0 ] && ! grep -q "facter.json" "$HOST_DIR"/*.nix 2>/dev/null; then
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
    echo "[..] nixos-facter not on target yet; running kexec phase first to capture facter.json..."
    local kexec_facter_args=(
      "${ANYWHERE_SSH_OPTS[@]}"
      --phases kexec
      --generate-hardware-config nixos-facter "$tmp_facter"
      --store-paths /dev/null /dev/null
      --no-substitute-on-destination
    )
    if [ -n "$KEXEC_TARBALL" ]; then
      kexec_facter_args+=(--kexec "$KEXEC_TARBALL")
    fi
    nixos-anywhere "${kexec_facter_args[@]}" --target-host "$TARGET"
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
  HOST_IDENTITY_PATH=""
  MASTER_IDENTITIES=()
  USERS_LIST=()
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
      --apply 'cfg: {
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
        facterEnabled = cfg.hardware.facter.enable;
        hostIdentityPath =
          if cfg.age.identityPaths != [ ]
          then builtins.head cfg.age.identityPaths
          else null;
        masterIdentities = map (m: toString m.identity) (cfg.age.rekey.masterIdentities or [ ]);
        users = builtins.attrNames (cfg.baseline.host.users or { });
      }' \
      "$FLAKE_DIR#nixosConfigurations.$HOST.config"
  )"

  HOSTNAME="$(jq -r '.hostname' <<< "$meta_json")"
  DISK_ENABLED="$(jq -r '.diskEnabled' <<< "$meta_json")"
  DISK_DEVICE="$(jq -r '.diskDevice // ""' <<< "$meta_json")"
  LUKS_NAME="$(jq -r '.luksName' <<< "$meta_json")"
  LUKS_PASSWORD_FILE="$(jq -r '.luksPasswordFile' <<< "$meta_json")"
  LUKS_DEVICE="$(jq -r '.luksDevice // ""' <<< "$meta_json")"
  SECUREBOOT_ENABLED="$(jq -r '.securebootEnabled' <<< "$meta_json")"
  HOST_IDENTITY_PATH="$(jq -r '.hostIdentityPath // ""' <<< "$meta_json")"
  mapfile -t MASTER_IDENTITIES < <(jq -r '.masterIdentities[]' <<< "$meta_json")
  mapfile -t USERS_LIST < <(jq -r '.users[]' <<< "$meta_json")

  if [ -n "$LUKS_DEVICE_OVERRIDE" ]; then
    LUKS_DEVICE="$LUKS_DEVICE_OVERRIDE"
  fi
}

print_plan() {
  echo "=== Bootstrap Plan ==="
  echo "  Host:        $HOST (hostname: $HOSTNAME)"
  echo "  Mode:        $MODE${TARGET:+ -> $TARGET}"
  echo "  Disko/LUKS:  $DISK_ENABLED (device: ${DISK_DEVICE:-n/a}, luks: ${LUKS_DEVICE:-n/a})"
  if [ "$SECUREBOOT_ENABLED" = "true" ]; then
    echo "  Secure Boot: enabled (Lanzaboote autoGenerateKeys + autoEnrollKeys + measuredBoot)"
  else
    echo "  Secure Boot: disabled"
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

  if [ ! -f "$host_key_age" ]; then
    echo "[..] Generating agenix bootstrap keys for $HOST (touch YubiKey if prompted)..."
    (cd "$FLAKE_DIR" && agenix generate --tags "bootstrap-$HOSTNAME")
    git_stage "$HOST_DIR"
    (cd "$FLAKE_DIR" && agenix rekey)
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
    mkdir -p "$(dirname "$dest_priv")"
    echo "[..] Decrypting host identity $host_key_age -> $HOST_IDENTITY_PATH (touch YubiKey if prompted)..."
    (umask 077 && rage -d "${rage_id_args[@]}" "$host_key_age" > "$dest_priv")
    if [ -f "$host_key_pub" ]; then
      install -m 644 "$host_key_pub" "$dest_priv.pub"
    fi
    echo "[ok] Staged host identity key for first-boot agenix decryption."
  else
    echo "[!!] Skipping host key staging ($host_key_age or age identity not found)."
  fi

  local u user_key_age user_key_pub user_ssh_dir
  for u in "${USERS_LIST[@]}"; do
    user_key_age="$HOST_DIR/$u.age"
    user_key_pub="$HOST_DIR/$u.pub"
    if [ -f "$user_key_age" ] && [ "${#rage_id_args[@]}" -gt 0 ]; then
      user_ssh_dir="$EXTRA_FILES/home/$u/.ssh"
      mkdir -p "$user_ssh_dir"
      chmod 700 "$user_ssh_dir"
      echo "[..] Decrypting user identity $user_key_age -> /home/$u/.ssh/id_$HOSTNAME..."
      (umask 077 && rage -d "${rage_id_args[@]}" "$user_key_age" > "$user_ssh_dir/id_$HOSTNAME")
      if [ -f "$user_key_pub" ]; then
        install -m 644 "$user_key_pub" "$user_ssh_dir/id_$HOSTNAME.pub"
      fi
      STAGED_USERS+=("$u")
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
    anywhere_args+=(
      --store-paths "$DISKO_SCRIPT" "$TARGET_TOPLEVEL"
      --no-substitute-on-destination
    )
  else
    anywhere_args+=(--flake "$FLAKE_DIR#$HOST")
  fi

  if [ -n "$KEXEC_TARBALL" ]; then
    anywhere_args+=(--kexec "$KEXEC_TARBALL")
  fi

  if [ "$DISK_ENABLED" = "true" ]; then
    anywhere_args+=(--disk-encryption-keys "$LUKS_PASSWORD_FILE" "$TEMP_LUKS_KEY")
  fi

  echo "[..] Running nixos-anywhere against $TARGET..."
  nixos-anywhere "${anywhere_args[@]}" --target-host "$TARGET"

  local u
  for u in "${STAGED_USERS[@]}"; do
    # shellcheck disable=SC2029
    ssh "${SSH_OPTS[@]}" "$TARGET" \
      "nixos-enter --root /mnt -- chown -R $(printf '%q' "$u"): $(printf '%q' "/home/$u/.ssh") 2>/dev/null || true"
  done

  if [ "$SECUREBOOT_ENABLED" = "true" ]; then
    echo "[..] Clearing premature installer pcrlock policy on $TARGET..."
    # shellcheck disable=SC2029
    ssh "${SSH_OPTS[@]}" "$TARGET" "$PCRLOCK_CLEANUP_CMD"
  fi

  if [ "$DISK_ENABLED" = "true" ] && [ "$SKIP_RECOVERY_KEY" -eq 0 ] && [ "$BACKUP_PASSWORD" -eq 0 ]; then
    echo "[..] Enrolling standalone LUKS backup recovery key on $TARGET ($LUKS_DEVICE)..."
    # shellcheck disable=SC2016
    local remote_enroll_cmd='set -euo pipefail; cred_dir=$(mktemp -d); trap "rm -rf $cred_dir" EXIT; chmod 700 "$cred_dir"; (umask 077 && cat > "$cred_dir/cryptenroll.passphrase"); CREDENTIALS_DIRECTORY="$cred_dir" systemd-cryptenroll --recovery-key "$1"'
    local recovery_key
    # shellcheck disable=SC2029
    recovery_key="$(
      ssh "${SSH_OPTS[@]}" "$TARGET" \
        "bash -c $(printf '%q' "$remote_enroll_cmd") -- $(printf '%q' "$LUKS_DEVICE")" \
        < "$TEMP_LUKS_KEY"
    )"
    record_recovery_key "$recovery_key"
  fi

  if [ "$DISK_ENABLED" = "true" ]; then
    # shellcheck disable=SC2029
    ssh "${SSH_OPTS[@]}" "$TARGET" "rm -f $(printf '%q' "$LUKS_PASSWORD_FILE")" || true
  fi

  if [ "$NO_REBOOT" -eq 0 ]; then
    echo "[..] Unmounting /mnt and rebooting $TARGET..."
    ssh "${SSH_OPTS[@]}" "$TARGET" \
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
      disko --mode destroy,format,mount --flake "$FLAKE_DIR#$HOST"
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
    nixos-install --flake "$FLAKE_DIR#$HOST" --no-root-passwd
  fi

  local u
  for u in "${STAGED_USERS[@]}"; do
    nixos-enter --root /mnt -- chown -R "$u:" "/home/$u/.ssh" 2>/dev/null || true
  done

  if [ "$SECUREBOOT_ENABLED" = "true" ]; then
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
  init_ssh_opts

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

  if [ "$MODE" = "remote" ]; then
    run_remote_install
  else
    run_local_install
  fi

  print_next_steps
}

main "$@"
