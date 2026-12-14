set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
FLAKE_DIR="."
STALE_DAYS=90
EXPIRES_DAYS=90
OPEN_BROWSER=0
NO_REKEY=0
STAGE_GIT=0
UPLOAD_SSH=0
HOSTKEY_HOST=""
HOSTKEY_TARGET=""
SSH_IDENTITY=""

MANIFEST_JSON=""
MASTER_IDENTITY=""
WORK_DIR=""
declare -A BACKUPS=()
declare -a ROTATED_FILES=()

# ---------------------------------------------------------------------------
# Usage & argument parsing
# ---------------------------------------------------------------------------
usage() {
  cat <<'EOF'
Usage:
  rotate-secrets status [--stale-days N] [--flake <dir>]
  rotate-secrets auto [--days N] [--no-rekey] [--stage] [--flake <dir>]
  rotate-secrets <selector...> [options]
  rotate-secrets hostkey <host> --target root@<addr> [options]

Selectors (derived dynamically from age.secrets in the flake):
  <tag>       Any generator tag declared on secrets (e.g. tokens, gitlab, github,
              cachix, codeium, password, ssh, derived, nix)
  <id>        Any secret attribute name (e.g. github-token, ssh-key)
  <file>      Any repo-relative secret path
  all         All rotatable secrets (auto + interactive + local; excludes
              host-deploy and pinned secrets)

Options:
  --flake <dir>          Path to dotfiles flake root (default: current dir)
  --stale-days <N>       Age threshold in days for `status` warnings (default: 90)
  --days <N>             Expiry horizon in days for API self-rotation (default: 90)
  --open                 Open web token settings pages in default browser
  --upload-ssh           Upload companion .pub key(s) for rotated `ssh`-tagged secrets
  --no-rekey             Skip running `agenix rekey` after rotation
  --stage, -a            Stage rotated files with `git add`
  --target <user@host>   SSH target for `hostkey` deployment (e.g. root@192.168.0.10)
  --ssh-identity <file>  SSH identity file for `hostkey` deployment
  -h, --help             Show this help
EOF
}

require_arg() {
  if [ "$1" -lt 2 ]; then
    echo "Error: Option '$2' requires an argument." >&2
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Manifest loading (single source of truth from flake configuration)
# ---------------------------------------------------------------------------
load_manifest() {
  MANIFEST_JSON="$(nix eval --json "$FLAKE_DIR#packages.$SYSTEM.rotate-secrets.manifest")"
  MASTER_IDENTITY="$(jq -r '.masterIdentity // ""' <<< "$MANIFEST_JSON")"
}

# ---------------------------------------------------------------------------
# Backup & rollback safety net
# ---------------------------------------------------------------------------
init_work_dir() {
  if [ -z "$WORK_DIR" ]; then
    WORK_DIR="$(mktemp -d)"
    chmod 700 "$WORK_DIR"
  fi
}

backup_file() {
  local rel="$1"
  local full="$FLAKE_DIR/$rel"
  init_work_dir
  if [ -e "$full" ] && [ -z "${BACKUPS[$rel]+x}" ]; then
    local dst="$WORK_DIR/backup/$rel"
    mkdir -p "$(dirname "$dst")"
    cp -a "$full" "$dst"
    BACKUPS[$rel]="$dst"
  fi
}

restore_backups() {
  local rel
  for rel in "${!BACKUPS[@]}"; do
    cp -a "${BACKUPS[$rel]}" "$FLAKE_DIR/$rel"
  done
}

clear_backups() {
  BACKUPS=()
}

cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ] && [ "${#BACKUPS[@]}" -gt 0 ]; then
    echo "[!!] Aborted (exit $rc); restoring original secret files from backup..." >&2
    restore_backups
  fi
  if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
    rm -rf "$WORK_DIR"
  fi
}
trap cleanup EXIT

record_rotated() {
  local rel="$1"
  local existing
  for existing in "${ROTATED_FILES[@]}"; do
    [ "$existing" = "$rel" ] && return 0
  done
  ROTATED_FILES+=("$rel")
}

# ---------------------------------------------------------------------------
# Status table (100% derived from manifest)
# ---------------------------------------------------------------------------
print_status_row() {
  local label="$1"
  local mode="$2"
  local tags="$3"
  local rel="$4"
  local full="$FLAKE_DIR/$rel"
  local now_ts
  now_ts="$(date +%s)"

  if [ ! -f "$full" ]; then
    printf '%-23s %-12s %-12s %-13s %-30s %s\n' "$label" "$mode" "missing" "MISSING" "$tags" "$rel"
    return
  fi

  local commit_ts commit_date age_days status_txt
  commit_ts="$(git -C "$FLAKE_DIR" log -1 --format=%ct -- "$rel" 2>/dev/null || true)"
  if [ -z "$commit_ts" ]; then
    commit_date="uncommitted"
    status_txt="new"
  else
    commit_date="$(git -C "$FLAKE_DIR" log -1 --format=%cs -- "$rel")"
    age_days=$(( (now_ts - commit_ts) / 86400 ))
    if [ "$mode" = "pinned" ]; then
      status_txt="pinned(${age_days}d)"
    elif [ "$age_days" -ge "$STALE_DAYS" ]; then
      status_txt="STALE(${age_days}d)"
    else
      status_txt="ok(${age_days}d)"
    fi
  fi

  printf '%-23s %-12s %-12s %-13s %-30s %s\n' "$label" "$mode" "$commit_date" "$status_txt" "$tags" "$rel"
}

cmd_status() {
  printf '%-23s %-12s %-12s %-13s %-30s %s\n' "SECRET" "MODE" "LAST ROTATED" "STATUS" "TAGS" "FILE"
  printf '%-23s %-12s %-12s %-13s %-30s %s\n' "------" "----" "------------" "------" "----" "----"

  local -A seen_groups=()
  local entry id mode group tags file
  while IFS= read -r entry; do
    id="$(jq -r '.id' <<< "$entry")"
    mode="$(jq -r '.mode' <<< "$entry")"
    group="$(jq -r '.group // ""' <<< "$entry")"
    tags="$(jq -r '(.tags // []) | join(",")' <<< "$entry")"
    file="$(jq -r '.file' <<< "$entry")"

    if [ -n "$group" ]; then
      if [ -n "${seen_groups[$group]+x}" ]; then
        continue
      fi
      seen_groups[$group]=1
      local count
      count="$(jq -r --arg g "$group" '[.secrets[] | select(.group == $g)] | length' <<< "$MANIFEST_JSON")"
      print_status_row "${group}(${count})" "$mode" "${tags:--}" "$file"
    else
      print_status_row "$id" "$mode" "${tags:--}" "$file"
    fi
  done < <(jq -c '.secrets[]' <<< "$MANIFEST_JSON")
}

# ---------------------------------------------------------------------------
# Generic secret rotation primitives (driven by manifest metadata)
# ---------------------------------------------------------------------------
upload_ssh_pubkey() {
  local pub_rel="$1"
  local pub_file="$FLAKE_DIR/$pub_rel"
  local title
  title="dotfiles-$(date -u +%Y-%m-%d)"
  [ -f "$pub_file" ] || return 0

  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    echo "[..] Uploading $pub_rel to GitHub via gh..." >&2
    if gh ssh-key add "$pub_file" --title "$title"; then
      echo "[ok] Uploaded SSH public key to GitHub ($title)." >&2
    else
      echo "[!!] Failed to upload SSH key via gh; add $pub_rel manually on GitHub." >&2
    fi
  else
    echo "[..] Tip: Add $pub_rel to GitHub (https://github.com/settings/ssh/new) or install/auth 'gh'." >&2
  fi

  # Discover GitLab token secret dynamically by tag rather than hardcoding a path
  local gl_rel
  gl_rel="$(jq -r '[.secrets[] | select(.tags | index("gitlab"))][0].file // ""' <<< "$MANIFEST_JSON")"
  if [ -n "$gl_rel" ] && [ -s "$FLAKE_DIR/$gl_rel" ] && [ -n "$MASTER_IDENTITY" ] && [ -f "$MASTER_IDENTITY" ]; then
    local gl_token pubkey_str payload http_code
    if gl_token="$(rage -d -i "$MASTER_IDENTITY" "$FLAKE_DIR/$gl_rel" 2>/dev/null | tr -d '[:space:]')" && [ -n "$gl_token" ]; then
      pubkey_str="$(cat "$pub_file")"
      payload="$(jq -nc --arg t "$title" --arg k "$pubkey_str" '{title: $t, key: $k}')"
      http_code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST \
        -H "PRIVATE-TOKEN: $gl_token" \
        -H "Content-Type: application/json" \
        -d "$payload" \
        https://gitlab.com/api/v4/user/keys || echo "000")"
      if [ "$http_code" = "201" ]; then
        echo "[ok] Uploaded SSH public key to GitLab ($title)." >&2
      else
        echo "[!!] GitLab SSH key upload returned HTTP $http_code (token may lack 'api' scope); add $pub_rel manually if needed." >&2
      fi
    fi
  fi
}

rotate_secret_entry() {
  local entry="$1"
  local noninteractive="${2:-0}"

  local file pass_prev first_companion=""
  file="$(jq -r '.file' <<< "$entry")"
  pass_prev="$(jq -r '.passPreviousFile' <<< "$entry")"

  backup_file "$file"

  local comp
  while IFS= read -r comp; do
    [ -n "$comp" ] || continue
    backup_file "$comp"
    if [ -z "$first_companion" ]; then
      first_companion="$FLAKE_DIR/$comp"
    fi
  done < <(jq -r '.companionFiles[]' <<< "$entry")

  local prev_copy=""
  if [ "$pass_prev" = "true" ] && [ -n "${BACKUPS[$file]+x}" ]; then
    prev_copy="${BACKUPS[$file]}"
  fi

  (
    cd "$FLAKE_DIR"
    ROTATE_PREV_FILE="$prev_copy" \
    ROTATE_COMPANION_FILE="$first_companion" \
    ROTATE_EXPIRES_DAYS="$EXPIRES_DAYS" \
    ROTATE_OPEN_BROWSER="$OPEN_BROWSER" \
    ROTATE_NONINTERACTIVE="$noninteractive" \
      agenix generate -f "$file"
  )

  record_rotated "$file"
  while IFS= read -r comp; do
    [ -n "$comp" ] || continue
    record_rotated "$comp"
  done < <(jq -r '.companionFiles[]' <<< "$entry")

  if jq -e '.tags | index("ssh") != null' <<< "$entry" >/dev/null 2>&1; then
    local pub_rel
    pub_rel="$(jq -r '.companionFiles[0] // ""' <<< "$entry")"
    if [ -n "$pub_rel" ]; then
      if [ "$UPLOAD_SSH" -eq 1 ]; then
        upload_ssh_pubkey "$pub_rel"
      else
        echo "[..] Note: Remember to update $pub_rel on GitHub/GitLab (or pass --upload-ssh) and rebuild hosts for authorizedKeys." >&2
      fi
    fi
  fi
}

cascade_derived_for_rotated() {
  [ "${#ROTATED_FILES[@]}" -gt 0 ] || return 0

  local rotated_json
  rotated_json="$(printf '%s\n' "${ROTATED_FILES[@]}" | jq -R . | jq -s .)"

  local -a derived_files=()
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    derived_files+=("$f")
  done < <(jq -r --argjson rot "$rotated_json" '
    .secrets[]
    | select(.mode == "derived" and .hasGenerator)
    | select((.dependencies | any(. as $d | $rot | index($d) != null)))
    | .file
  ' <<< "$MANIFEST_JSON")

  [ "${#derived_files[@]}" -gt 0 ] || return 0

  for f in "${derived_files[@]}"; do
    backup_file "$f"
  done

  echo "[..] Cascading derived secrets: ${derived_files[*]}..." >&2
  (
    cd "$FLAKE_DIR"
    agenix generate "${derived_files[@]}"
  )

  for f in "${derived_files[@]}"; do
    record_rotated "$f"
  done
}

finalize_rotation() {
  if [ "$STAGE_GIT" -eq 1 ] && [ "${#ROTATED_FILES[@]}" -gt 0 ]; then
    echo "[..] Staging rotated files in git..." >&2
    git -C "$FLAKE_DIR" add "${ROTATED_FILES[@]}"
  fi

  if [ "$NO_REKEY" -eq 0 ]; then
    echo "[..] Rekeying secrets with agenix rekey..." >&2
    (cd "$FLAKE_DIR" && agenix rekey)
  fi

  clear_backups
  echo "" >&2
  echo "[ok] Secret rotation complete. Review changes with 'git status' and rebuild affected hosts." >&2
}

# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------
cmd_auto() {
  local -a entries=()
  local entry
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    entries+=("$entry")
  done < <(jq -c '.secrets[] | select(.mode == "auto" and .hasGenerator)' <<< "$MANIFEST_JSON")

  if [ "${#entries[@]}" -eq 0 ]; then
    echo "[..] No secrets with rotation.mode = \"auto\" found in flake." >&2
    return 0
  fi

  echo "[..] Running unattended rotation for ${#entries[@]} secret(s)..." >&2
  for entry in "${entries[@]}"; do
    rotate_secret_entry "$entry" 1
  done

  cascade_derived_for_rotated
  finalize_rotation
}

cmd_select() {
  local -a selectors=("$@")
  local -A selected_by_file=()
  local -a ordered_files=()

  local sel matches entry file
  for sel in "${selectors[@]}"; do
    if [ "$sel" = "all" ]; then
      matches="$(jq -c '.secrets[] | select(.hasGenerator and (.mode == "auto" or .mode == "interactive" or .mode == "local"))' <<< "$MANIFEST_JSON")"
    else
      matches="$(jq -c --arg s "$sel" '
        .secrets[]
        | select(.hasGenerator)
        | select(
            .file == $s
            or (
              .mode != "host-deploy"
              and .mode != "pinned"
              and (.id == $s or (.tags | index($s) != null) or .mode == $s)
            )
          )
      ' <<< "$MANIFEST_JSON")"
    fi

    if [ -z "$matches" ]; then
      echo "Error: Selector '$sel' matched no rotatable secrets. Run 'rotate-secrets status' to inspect available secrets and tags." >&2
      exit 1
    fi

    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      file="$(jq -r '.file' <<< "$entry")"
      if [ -z "${selected_by_file[$file]+x}" ]; then
        selected_by_file[$file]="$entry"
        ordered_files+=("$file")
      fi
    done <<< "$matches"
  done

  for file in "${ordered_files[@]}"; do
    rotate_secret_entry "${selected_by_file[$file]}" 0
  done

  cascade_derived_for_rotated
  finalize_rotation
}

cmd_hostkey() {
  if [ -z "$HOSTKEY_HOST" ] || [ -z "$HOSTKEY_TARGET" ]; then
    echo "Error: 'hostkey' requires <host> and --target <user@addr>." >&2
    exit 1
  fi

  local tag="bootstrap-$HOSTKEY_HOST"
  local -a entries=()
  local entry
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    entries+=("$entry")
  done < <(jq -c --arg t "$tag" '.secrets[] | select(.mode == "host-deploy" and .hasGenerator and (.tags | index($t) != null))' <<< "$MANIFEST_JSON")

  if [ "${#entries[@]}" -eq 0 ]; then
    echo "Error: No host-deploy secrets tagged '$tag' found in flake." >&2
    exit 1
  fi

  local -a ssh_opts=()
  if [ -n "$SSH_IDENTITY" ]; then
    ssh_opts+=(-i "$SSH_IDENTITY")
  fi

  echo "[..] Checking SSH reachability to $HOSTKEY_TARGET before rotating keys..." >&2
  if ! ssh "${ssh_opts[@]}" "$HOSTKEY_TARGET" "true"; then
    echo "Error: Cannot reach $HOSTKEY_TARGET via SSH; aborting before modifying any keys." >&2
    exit 1
  fi

  local -a files_to_gen=()
  local file comp
  for entry in "${entries[@]}"; do
    file="$(jq -r '.file' <<< "$entry")"
    backup_file "$file"
    files_to_gen+=("$file")
    while IFS= read -r comp; do
      [ -n "$comp" ] || continue
      backup_file "$comp"
    done < <(jq -r '.companionFiles[]' <<< "$entry")
  done

  echo "[..] Generating fresh host-deploy identity keys for $HOSTKEY_HOST (${files_to_gen[*]})..." >&2
  (cd "$FLAKE_DIR" && agenix generate -f "${files_to_gen[@]}")

  local deploy_path deploy_owner
  for entry in "${entries[@]}"; do
    file="$(jq -r '.file' <<< "$entry")"
    deploy_path="$(jq -r '.deployPath // ""' <<< "$entry")"
    deploy_owner="$(jq -r '.deployOwner // ""' <<< "$entry")"

    record_rotated "$file"
    while IFS= read -r comp; do
      [ -n "$comp" ] || continue
      record_rotated "$comp"
    done < <(jq -r '.companionFiles[]' <<< "$entry")

    if [ -n "$deploy_path" ]; then
      echo "[..] Deploying $file -> $HOSTKEY_TARGET:$deploy_path (keeping .bak)..." >&2
      # shellcheck disable=SC2029
      rage -d -i "$MASTER_IDENTITY" "$FLAKE_DIR/$file" | \
        ssh "${ssh_opts[@]}" "$HOSTKEY_TARGET" \
          'sh -seu -c '\''
            dst="$1"
            owner="$2"
            mkdir -p "$(dirname "$dst")"
            [ -f "$dst" ] && cp -a "$dst" "$dst.bak"
            umask 077
            cat > "$dst.new"
            chmod 600 "$dst.new"
            [ -n "$owner" ] && chown "$owner" "$dst.new" || true
            mv "$dst.new" "$dst"
          '\'' _ ' "$(printf '%q' "$deploy_path")" "$(printf '%q' "$deploy_owner")"
    fi
  done

  # Stage new .pub/.age so flake evaluation + agenix rekey see the new hostPubkey immediately
  git -C "$FLAKE_DIR" add "${ROTATED_FILES[@]}"
  finalize_rotation
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------
main() {
  local -a raw_args=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --flake)
        require_arg $# "$1"
        FLAKE_DIR="$2"
        shift 2
        ;;
      --stale-days)
        require_arg $# "$1"
        STALE_DAYS="$2"
        shift 2
        ;;
      --days)
        require_arg $# "$1"
        EXPIRES_DAYS="$2"
        shift 2
        ;;
      --open)
        OPEN_BROWSER=1
        shift
        ;;
      --upload-ssh)
        UPLOAD_SSH=1
        shift
        ;;
      --no-rekey)
        NO_REKEY=1
        shift
        ;;
      --stage|-a)
        STAGE_GIT=1
        shift
        ;;
      --target)
        require_arg $# "$1"
        HOSTKEY_TARGET="$2"
        shift 2
        ;;
      --ssh-identity)
        require_arg $# "$1"
        SSH_IDENTITY="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -*)
        echo "Error: Unknown option '$1'." >&2
        usage >&2
        exit 1
        ;;
      *)
        raw_args+=("$1")
        shift
        ;;
    esac
  done

  if [ "${#raw_args[@]}" -eq 0 ]; then
    usage
    exit 1
  fi

  FLAKE_DIR="$(realpath "$FLAKE_DIR")"
  if [ ! -f "$FLAKE_DIR/flake.nix" ]; then
    echo "Error: No flake.nix found in '$FLAKE_DIR'. Pass --flake <dir> or run from repo root." >&2
    exit 1
  fi

  load_manifest

  case "${raw_args[0]}" in
    status)
      cmd_status
      ;;
    auto)
      cmd_auto
      ;;
    hostkey)
      HOSTKEY_HOST="${raw_args[1]:-}"
      cmd_hostkey
      ;;
    *)
      cmd_select "${raw_args[@]}"
      ;;
  esac
}

main "$@"
