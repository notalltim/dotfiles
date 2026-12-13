{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkDefault
    mkEnableOption
    mkForce
    mkIf
    ;
  cfg = config.baseline.secureboot;
  diskCfg = config.baseline.disk;
  lbCfg = config.boot.lanzaboote;

  defaultLuksDevice =
    if diskCfg.enable then config.boot.initrd.luks.devices.${diskCfg.luksName}.device or null else null;

  enrollTpmScript = pkgs.writeShellApplication {
    name = "baseline-enroll-tpm";
    runtimeInputs = with pkgs; [
      coreutils
      cryptsetup
      jq
      sbctl
      systemd
      tpm2-tools
    ];
    text = ''
      set -euo pipefail

      DEVICE=${lib.escapeShellArg (if defaultLuksDevice != null then defaultLuksDevice else "")}
      PCRLOCK_POLICY=${lib.escapeShellArg lbCfg.measuredBoot.pcrlockPolicy}
      INSTALL_HOOK=${lib.escapeShellArg config.boot.loader.external.installHook}
      MEASURED_BOOT=${lib.boolToString lbCfg.measuredBoot.enable}
      WITH_PIN=${lib.boolToString (if diskCfg.enable then diskCfg.tpm2.withPin else true)}
      WIPE_PASSWORD=0
      ENROLL_RECOVERY=0
      SKIP_SB_CHECK=0
      RECOVERY_OUT=""
      UNLOCK_KEY_FILE=""
      TPM_PIN_FILE=""

      usage() {
        cat <<'EOF'
      Usage: baseline-enroll-tpm [options]

      Verifies Secure Boot and measured boot (systemd-pcrlock), ensures a
      standalone backup recovery key is enrolled, binds LUKS2 unlock to TPM2
      (+ PIN), and optionally wipes the temporary bootstrap password slot.

      Options:
        --device <path>            LUKS2 block device (defaults to NixOS config)
        --enroll-recovery-key      Enroll a new standalone recovery key if missing
        --recovery-key-out <path>  Write newly generated recovery key to file (0600)
        --wipe-password            Wipe password keyslots after TPM2 + backup verified
        --unlock-key-file <path>   Existing LUKS passphrase/keyfile (non-interactive)
        --tpm-pin-file <path>      TPM2 PIN file (non-interactive, for automation/tests)
        --skip-sb-check            Skip UEFI Secure Boot enabled assertion
        -h, --help                 Show this help
      EOF
      }

      require_arg() {
        if [ "$1" -lt 2 ]; then
          echo "Error: Option '$2' requires an argument." >&2
          usage >&2
          exit 1
        fi
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          --device)
            require_arg $# "$1"
            DEVICE="$2"
            shift 2
            ;;
          --enroll-recovery-key)
            ENROLL_RECOVERY=1
            shift
            ;;
          --recovery-key-out)
            require_arg $# "$1"
            RECOVERY_OUT="$2"
            ENROLL_RECOVERY=1
            shift 2
            ;;
          --wipe-password)
            WIPE_PASSWORD=1
            shift
            ;;
          --unlock-key-file)
            require_arg $# "$1"
            UNLOCK_KEY_FILE="$2"
            shift 2
            ;;
          --tpm-pin-file)
            require_arg $# "$1"
            TPM_PIN_FILE="$2"
            shift 2
            ;;
          --skip-sb-check)
            SKIP_SB_CHECK=1
            shift
            ;;
          -h|--help)
            usage
            exit 0
            ;;
          *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        esac
      done

      if [ "$EUID" -ne 0 ]; then
        echo "Error: baseline-enroll-tpm must be run as root." >&2
        exit 1
      fi

      if [ -z "$DEVICE" ] || [ ! -b "$DEVICE" ]; then
        echo "Error: LUKS device '$DEVICE' not found. Pass --device <path>." >&2
        exit 1
      fi

      if [ "$SKIP_SB_CHECK" -eq 0 ]; then
        if ! bootctl status 2>/dev/null | grep -q "Secure Boot: enabled"; then
          echo "Error: UEFI Secure Boot is not enabled yet." >&2
          echo "Reboot first so systemd-boot can finish auto-enrolling Secure Boot keys." >&2
          exit 1
        fi
        echo "[ok] UEFI Secure Boot is enabled."
      fi

      if [ ! -e /dev/tpmrm0 ] && [ ! -e /dev/tpm0 ]; then
        echo "Error: No TPM2 device found (/dev/tpmrm0)." >&2
        exit 1
      fi
      echo "[ok] TPM2 device detected."

      if [ "$MEASURED_BOOT" = "true" ]; then
        if ! /run/current-system/systemd/lib/systemd/systemd-pcrlock is-supported >/dev/null 2>&1; then
          echo "Error: systemd-pcrlock reports this host is not supported." >&2
          exit 1
        fi
        echo "[..] Refreshing Lanzaboote measurements and systemd-pcrlock policy..."
        "$INSTALL_HOOK"
        if [ ! -f "$PCRLOCK_POLICY" ]; then
          echo "Error: Expected pcrlock policy at $PCRLOCK_POLICY was not generated." >&2
          exit 1
        fi
        echo "[ok] Measured boot policy ready at $PCRLOCK_POLICY."
      fi

      CRED_DIR=""
      cleanup() {
        if [ -n "$CRED_DIR" ] && [ -d "$CRED_DIR" ]; then
          rm -rf "$CRED_DIR"
        fi
      }
      trap cleanup EXIT

      if [ -n "$UNLOCK_KEY_FILE" ] || [ -n "$TPM_PIN_FILE" ]; then
        CRED_DIR="$(mktemp -d)"
        chmod 700 "$CRED_DIR"
        if [ -n "$UNLOCK_KEY_FILE" ]; then
          (umask 077 && tr -d '\r\n' < "$UNLOCK_KEY_FILE" > "$CRED_DIR/cryptenroll.passphrase")
        fi
        if [ -n "$TPM_PIN_FILE" ]; then
          (umask 077 && tr -d '\r\n' < "$TPM_PIN_FILE" > "$CRED_DIR/cryptenroll.new-tpm2-pin")
        fi
        export CREDENTIALS_DIRECTORY="$CRED_DIR"
      fi

      has_token_type() {
        local token_type="$1"
        cryptsetup luksDump "$DEVICE" --dump-json-metadata \
          | jq -e --arg t "$token_type" '.tokens | to_entries | any(.value.type == $t)' >/dev/null
      }

      has_password_keyslot() {
        cryptsetup luksDump "$DEVICE" --dump-json-metadata \
          | jq -e '
            (.tokens | to_entries | map(.value.keyslots[]) | unique) as $token_slots
            | (.keyslots | keys) - $token_slots
            | length > 0
          ' >/dev/null
      }

      if ! has_token_type "systemd-recovery"; then
        if [ "$ENROLL_RECOVERY" -eq 1 ]; then
          echo "[..] Enrolling standalone LUKS backup recovery key..."
          if [ -n "$RECOVERY_OUT" ]; then
            (umask 077 && systemd-cryptenroll --recovery-key "$DEVICE" > "$RECOVERY_OUT")
            echo "[ok] Recovery key saved to $RECOVERY_OUT (store securely offline!)."
          else
            systemd-cryptenroll --recovery-key "$DEVICE"
            echo "[!!] Save the recovery key above in a secure offline location!"
          fi
        elif [ "$WIPE_PASSWORD" -eq 1 ]; then
          echo "Error: Refusing --wipe-password without a standalone recovery key (systemd-recovery) enrolled on $DEVICE." >&2
          echo "Re-run with --enroll-recovery-key (or omit --wipe-password to keep your backup password)." >&2
          exit 1
        elif has_password_keyslot; then
          echo "[ok] Existing standalone backup password keyslot detected (keeping password slot)."
        else
          echo "Error: No standalone backup recovery key or password slot detected on $DEVICE." >&2
          echo "Re-run with --enroll-recovery-key before binding TPM2." >&2
          exit 1
        fi
      else
        echo "[ok] Existing standalone backup recovery key detected."
      fi

      ENROLL_ARGS=(
        --wipe-slot=tpm2
        --tpm2-device=auto
      )
      if [ "$WITH_PIN" = "true" ]; then
        ENROLL_ARGS+=(--tpm2-with-pin=yes)
      else
        ENROLL_ARGS+=(--tpm2-with-pin=no)
      fi
      if [ "$MEASURED_BOOT" = "true" ]; then
        ENROLL_ARGS+=(--tpm2-pcrlock="$PCRLOCK_POLICY")
      else
        ENROLL_ARGS+=(--tpm2-pcrs=0+7)
      fi

      echo "[..] Enrolling TPM2 unlock on $DEVICE..."
      systemd-cryptenroll "''${ENROLL_ARGS[@]}" "$DEVICE"
      echo "[ok] TPM2 enrollment complete."

      if [ "$WIPE_PASSWORD" -eq 1 ]; then
        if ! has_token_type "systemd-recovery" || ! has_token_type "systemd-tpm2"; then
          echo "Error: Refusing to wipe password slots without both recovery and TPM2 tokens verified." >&2
          exit 1
        fi
        echo "[..] Wiping temporary bootstrap password slot(s)..."
        systemd-cryptenroll --wipe-slot=password "$DEVICE"
        echo "[ok] Bootstrap password slot wiped. Unlock now uses TPM2 (+ PIN) or your backup recovery key."
      fi
    '';
  };
in
{
  options.baseline.secureboot.enable = mkEnableOption "Lanzaboote UEFI Secure Boot & Measured Boot";

  config = mkIf cfg.enable {
    boot.loader.systemd-boot.enable = mkForce false;

    boot.lanzaboote = {
      enable = true;
      pkiBundle = mkDefault "/var/lib/sbctl";
      configurationLimit = mkIf lbCfg.measuredBoot.enable (mkDefault 4);
      autoGenerateKeys.enable = mkDefault true;
      autoEnrollKeys = {
        enable = mkDefault true;
        autoReboot = mkDefault true;
        includeMicrosoftKeys = mkDefault true;
      };
      measuredBoot = {
        enable = mkDefault true;
        pcrs = mkDefault [
          0
          4
          7
        ];
      };
    };

    environment.systemPackages = with pkgs; [
      sbctl
      efivar
      tpm2-tss
      cryptsetup
      enrollTpmScript
    ];
  };
}
