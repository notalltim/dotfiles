# Reusable agenix-rekey secret generators.
#
# Important: generators for secrets shared across multiple hosts (e.g. under
# users/<user>/secrets/) MUST evaluate to an identical script string on every
# host (do not interpolate host-specific values like hostname or homeDirectory).
# All prompts/status output MUST go to stderr (>&2) and interactive input MUST
# be read from /dev/tty because stdout is piped directly into `rage -e`.
{ config, lib, ... }:
let
  inherit (lib) escapeShellArg removeSuffix;

  # Only used by per-host `hostkey` (each host has a distinct sourceFile).
  target =
    let
      isNixosConfiguration = config ? networking.hostName;
    in
    if isNixosConfiguration then config.networking.hostName else config.home.username;
in
{
  age.generators = {
    # Per-host / per-user agenix bootstrap hybrid post-quantum identity keypair
    # (ML-KEM-768 + X25519 via rage-keygen --pq -> AGE-SECRET-KEY-PQ-1... / age1pq1...).
    hostkey =
      {
        file,
        pkgs,
        name,
        ...
      }:
      ''
        privkey="$(${pkgs.rage}/bin/rage-keygen --pq 2>/dev/null)"
        printf '%s\n' "$privkey" | ${pkgs.rage}/bin/rage-keygen -y > ${escapeShellArg (removeSuffix ".age" file)}.pub
        echo "[ok] Generated hybrid PQ age identity (mlkem768x25519) for ${target}:${name}" >&2
        printf '%s\n' "$privkey"
      '';

    # Interactive yescrypt password hash for NixOS hashedPasswordFile
    password = { pkgs, ... }: ''
      [ -r /dev/tty ] || { echo "Error: Interactive TTY required to rotate password." >&2; exit 1; }
      attempts=0
      while [ "$attempts" -lt 3 ]; do
        attempts=$((attempts + 1))
        printf 'Enter new login password: ' >/dev/tty
        IFS= read -rsp "" pw1 </dev/tty
        printf '\n' >/dev/tty
        if [ -z "$pw1" ]; then
          echo "Password cannot be empty." >&2
          continue
        fi
        printf 'Confirm new login password: ' >/dev/tty
        IFS= read -rsp "" pw2 </dev/tty
        printf '\n' >/dev/tty
        if [ "$pw1" != "$pw2" ]; then
          echo "Passwords do not match; try again." >&2
          continue
        fi
        hash="$(printf '%s' "$pw1" | ${pkgs.mkpasswd}/bin/mkpasswd -m yescrypt -s)"
        unset pw1 pw2
        echo "[ok] Generated yescrypt password hash." >&2
        printf '%s\n' "$hash"
        exit 0
      done
      echo "Error: Failed to read matching password after 3 attempts." >&2
      exit 1
    '';

    # Unattended ed25519 user SSH keypair (updates adjacent id_ed25519.pub in repo)
    ssh-key = { file, pkgs, ... }: ''
      privkey=$( (exec 3>&1; ${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N "" -C "dotfiles-user-key" -f /proc/self/fd/3 <<<y >/dev/null 2>&1; true) )
      pubkey=$(printf '%s\n' "$privkey" | (exec 3<&0; ${pkgs.openssh}/bin/ssh-keygen -f /proc/self/fd/3 -y))
      if [ -n "''${ROTATE_COMPANION_FILE:-}" ]; then
        pub_out="$ROTATE_COMPANION_FILE"
      elif [ -f "$(dirname ${escapeShellArg file})/../id_ed25519.pub" ]; then
        pub_out="$(dirname ${escapeShellArg file})/../id_ed25519.pub"
      else
        pub_out=${escapeShellArg (removeSuffix ".age" file)}.pub
      fi
      printf '%s\n' "$pubkey" > "$pub_out"
      echo "[ok] Generated new ed25519 SSH keypair; wrote public key to $pub_out" >&2
      printf '%s\n' "$privkey"
    '';

    # Interactive GitHub PAT rotation with live API validation
    github-token = { pkgs, ... }: ''
      [ -r /dev/tty ] || { echo "Error: Interactive TTY required to rotate GitHub token." >&2; exit 1; }
      url="https://github.com/settings/tokens"
      echo "[..] Create/regenerate a GitHub PAT at: $url" >&2
      if [ "''${ROTATE_OPEN_BROWSER:-0}" = "1" ] && command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$url" >/dev/null 2>&1 &
      fi
      while true; do
        printf 'Paste new GitHub token (hidden): ' >/dev/tty
        IFS= read -rsp "" token </dev/tty
        printf '\n' >/dev/tty
        token="$(printf '%s' "$token" | ${pkgs.coreutils}/bin/tr -d '[:space:]')"
        if [ -z "$token" ]; then
          echo "Error: Empty token; aborting." >&2
          exit 1
        fi
        hdr_file="$(${pkgs.coreutils}/bin/mktemp)"
        body_file="$(${pkgs.coreutils}/bin/mktemp)"
        http_code="$(${pkgs.curl}/bin/curl -sS -D "$hdr_file" -o "$body_file" -w '%{http_code}' \
          -H "Authorization: Bearer $token" \
          -H "Accept: application/vnd.github+json" \
          https://api.github.com/user || echo "000")"
        if [ "$http_code" = "200" ]; then
          login="$(${pkgs.jq}/bin/jq -r '.login // "unknown"' "$body_file")"
          scopes="$(${pkgs.gnugrep}/bin/grep -i '^x-oauth-scopes:' "$hdr_file" | ${pkgs.coreutils}/bin/cut -d: -f2- | ${pkgs.coreutils}/bin/tr -d '\r' || true)"
          ${pkgs.coreutils}/bin/rm -f "$hdr_file" "$body_file"
          echo "[ok] Validated GitHub token for @$login''${scopes:+ (scopes:$scopes)}" >&2
          printf '%s\n' "$token"
          exit 0
        fi
        ${pkgs.coreutils}/bin/rm -f "$hdr_file" "$body_file"
        echo "[!!] GitHub API validation returned HTTP $http_code." >&2
        printf 'Retry [r], accept anyway [a], or cancel [c]? ' >/dev/tty
        IFS= read -r choice </dev/tty
        case "$choice" in
          a|A)
            printf '%s\n' "$token"
            exit 0
            ;;
          r|R) continue ;;
          *) exit 1 ;;
        esac
      done
    '';

    # GitLab PAT rotation: tries unattended self-rotate API first, falls back to
    # interactive prompt + live API validation if expired or lacking self_rotate scope.
    gitlab-token =
      {
        decrypt,
        file,
        pkgs,
        ...
      }:
      ''
        days="''${ROTATE_EXPIRES_DAYS:-90}"
        expires_at="$(${pkgs.coreutils}/bin/date -u -d "+''${days} days" +%Y-%m-%d)"
        prev_file="''${ROTATE_PREV_FILE:-}"
        if [ -z "$prev_file" ] && [ -s ${escapeShellArg file} ]; then
          prev_file=${escapeShellArg file}
        fi

        if [ -n "$prev_file" ] && [ -s "$prev_file" ]; then
          echo "[..] Attempting unattended GitLab PAT self-rotation (expires $expires_at)..." >&2
          if current_token="$(${decrypt} "$prev_file" 2>/dev/null | ${pkgs.coreutils}/bin/tr -d '[:space:]')" && [ -n "$current_token" ]; then
            resp_file="$(${pkgs.coreutils}/bin/mktemp)"
            http_code="$(${pkgs.curl}/bin/curl -sS -X POST -o "$resp_file" -w '%{http_code}' \
              -H "PRIVATE-TOKEN: $current_token" \
              "https://gitlab.com/api/v4/personal_access_tokens/self/rotate?expires_at=$expires_at" || echo "000")"
            if [ "$http_code" = "200" ]; then
              if new_token="$(${pkgs.jq}/bin/jq -er '.token' "$resp_file" 2>/dev/null)"; then
                new_exp="$(${pkgs.jq}/bin/jq -r '.expires_at // "unknown"' "$resp_file")"
                ${pkgs.coreutils}/bin/rm -f "$resp_file"
                echo "[ok] Rotated GitLab PAT automatically via API (expires: $new_exp)." >&2
                printf '%s\n' "$new_token"
                exit 0
              fi
            fi
            err_msg="$(${pkgs.jq}/bin/jq -r '.message // .error // ""' "$resp_file" 2>/dev/null || true)"
            ${pkgs.coreutils}/bin/rm -f "$resp_file"
            echo "[!!] GitLab self-rotate failed (HTTP $http_code''${err_msg:+: $err_msg})." >&2
            echo "     (Self-rotation requires an active token with 'self_rotate' or 'api' scope.)" >&2
          else
            echo "[!!] Could not decrypt existing GitLab token for API self-rotation." >&2
          fi
        fi

        if [ "''${ROTATE_NONINTERACTIVE:-0}" = "1" ]; then
          echo "Error: Non-interactive GitLab rotation failed; run interactively to replace token." >&2
          exit 1
        fi

        [ -r /dev/tty ] || { echo "Error: Interactive TTY required for GitLab token fallback." >&2; exit 1; }
        url="https://gitlab.com/-/user_settings/personal_access_tokens"
        echo "[..] Create a GitLab PAT (tip: include 'self_rotate' scope for unattended rotation next time): $url" >&2
        if [ "''${ROTATE_OPEN_BROWSER:-0}" = "1" ] && command -v xdg-open >/dev/null 2>&1; then
          xdg-open "$url" >/dev/null 2>&1 &
        fi
        while true; do
          printf 'Paste new GitLab token (hidden): ' >/dev/tty
          IFS= read -rsp "" token </dev/tty
          printf '\n' >/dev/tty
          token="$(printf '%s' "$token" | ${pkgs.coreutils}/bin/tr -d '[:space:]')"
          if [ -z "$token" ]; then
            echo "Error: Empty token; aborting." >&2
            exit 1
          fi
          body_file="$(${pkgs.coreutils}/bin/mktemp)"
          http_code="$(${pkgs.curl}/bin/curl -sS -o "$body_file" -w '%{http_code}' \
            -H "PRIVATE-TOKEN: $token" \
            https://gitlab.com/api/v4/personal_access_tokens/self || echo "000")"
          if [ "$http_code" = "200" ]; then
            name="$(${pkgs.jq}/bin/jq -r '.name // "PAT"' "$body_file")"
            exp="$(${pkgs.jq}/bin/jq -r '.expires_at // "none"' "$body_file")"
            scopes="$(${pkgs.jq}/bin/jq -r '(.scopes // []) | join(",")' "$body_file")"
            ${pkgs.coreutils}/bin/rm -f "$body_file"
            echo "[ok] Validated GitLab token '$name' (scopes: $scopes, expires: $exp)." >&2
            printf '%s\n' "$token"
            exit 0
          fi
          err_msg="$(${pkgs.jq}/bin/jq -r '.message // .error // ""' "$body_file" 2>/dev/null || true)"
          ${pkgs.coreutils}/bin/rm -f "$body_file"
          if [ "$http_code" = "403" ]; then
            echo "[!!] GitLab API returned HTTP 403''${err_msg:+ ($err_msg)}: token authenticated, but lacks 'read_api'/'self_rotate'/'api' scope to inspect /personal_access_tokens/self." >&2
          else
            echo "[!!] GitLab API validation returned HTTP $http_code''${err_msg:+ ($err_msg)}." >&2
          fi
          printf 'Retry [r], accept anyway [a], or cancel [c]? ' >/dev/tty
          IFS= read -r choice </dev/tty
          case "$choice" in
            a|A)
              printf '%s\n' "$token"
              exit 0
              ;;
            r|R) continue ;;
            *) exit 1 ;;
          esac
        done
      '';

    # Interactive Cachix auth token rotation with live API validation
    cachix-token = { pkgs, ... }: ''
      [ -r /dev/tty ] || { echo "Error: Interactive TTY required to rotate Cachix token." >&2; exit 1; }
      url="https://app.cachix.org/personal-auth-tokens"
      echo "[..] Create/rotate a Cachix auth token at: $url" >&2
      if [ "''${ROTATE_OPEN_BROWSER:-0}" = "1" ] && command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$url" >/dev/null 2>&1 &
      fi
      while true; do
        printf 'Paste new Cachix auth token (hidden): ' >/dev/tty
        IFS= read -rsp "" token </dev/tty
        printf '\n' >/dev/tty
        token="$(printf '%s' "$token" | ${pkgs.coreutils}/bin/tr -d '[:space:]')"
        if [ -z "$token" ]; then
          echo "Error: Empty token; aborting." >&2
          exit 1
        fi
        http_code="$(${pkgs.curl}/bin/curl -sS -o /dev/null -w '%{http_code}' \
          -H "Authorization: Bearer $token" \
          https://app.cachix.org/api/v1/cache || echo "000")"
        if [ "$http_code" = "200" ]; then
          echo "[ok] Validated Cachix personal auth token." >&2
          printf '%s\n' "$token"
          exit 0
        fi
        echo "[!!] Cachix personal API check returned HTTP $http_code (expected for cache-scoped tokens)." >&2
        printf 'Retry [r], accept token [a], or cancel [c]? ' >/dev/tty
        IFS= read -r choice </dev/tty
        case "$choice" in
          a|A)
            printf '%s\n' "$token"
            exit 0
            ;;
          r|R) continue ;;
          *) exit 1 ;;
        esac
      done
    '';

    # Interactive Windsurf / Codeium API key JSON generator
    codeium-apikey = { pkgs, ... }: ''
      [ -r /dev/tty ] || { echo "Error: Interactive TTY required to rotate Codeium API key." >&2; exit 1; }
      cache_cfg="''${XDG_CACHE_HOME:-$HOME/.cache}/nvim/codeium/config.json"
      if [ -f "$cache_cfg" ] && ${pkgs.jq}/bin/jq -e '.api_key | strings | length > 0' "$cache_cfg" >/dev/null 2>&1; then
        echo "[..] Found existing Codeium config at $cache_cfg" >&2
        printf 'Import key from %s [i] or paste new API key [p]? ' "$cache_cfg" >/dev/tty
        IFS= read -r choice </dev/tty
        if [ "$choice" = "i" ] || [ "$choice" = "I" ]; then
          ${pkgs.jq}/bin/jq -c '{api_key: .api_key}' "$cache_cfg"
          echo "[ok] Imported Codeium API key from $cache_cfg." >&2
          exit 0
        fi
      fi
      printf 'Paste new Codeium/Windsurf API key (hidden): ' >/dev/tty
      IFS= read -rsp "" key </dev/tty
      printf '\n' >/dev/tty
      key="$(printf '%s' "$key" | ${pkgs.coreutils}/bin/tr -d '[:space:]')"
      if [ -z "$key" ]; then
        echo "Error: Empty API key; aborting." >&2
        exit 1
      fi
      ${pkgs.jq}/bin/jq -nc --arg k "$key" '{api_key: $k}'
      echo "[ok] Formatted Codeium config.json." >&2
    '';
  };
}
