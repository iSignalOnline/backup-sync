#!/usr/bin/env bash
# Shared helpers for rocky-sync. Sourced by every script; not run directly.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PROJECT_DIR
DRY_RUN="${DRY_RUN:-0}"
YES="${YES:-0}"
export DRY_RUN YES

use_color() { [ -t "$1" ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != "dumb" ]; }

log() {
  local color="" reset=""
  if use_color 1; then color=$'\033[36m'; reset=$'\033[0m'; fi
  printf '%s[%s]%s %s\n' "$color" "$(date '+%Y-%m-%d %H:%M:%S')" "$reset" "$*"
}
warn() {
  local color="" reset=""
  if use_color 2; then color=$'\033[33m'; reset=$'\033[0m'; fi
  printf '[%s] %sWARNING:%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$color" "$reset" "$*" >&2
}
die() {
  local color="" reset=""
  if use_color 2; then color=$'\033[31m'; reset=$'\033[0m'; fi
  printf '[%s] %sERROR:%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$color" "$reset" "$*" >&2
  exit 1
}

is_dry_run() { [ "$DRY_RUN" = "1" ]; }

# run CMD...  — honour DRY_RUN
run() {
  if is_dry_run; then printf 'DRY-RUN: %s\n' "$*"; else "$@"; fi
}

have() { command -v "$1" >/dev/null 2>&1; }

require_tool() {
  have "$1" || die "required tool '$1' not found — run: make install-dep"
}

# --- .env ---------------------------------------------------------------
# Parse KEY=VALUE lines safely. Never `source` the file, never print values
# of keys that look secret.
load_env() {
  local env_file="$PROJECT_DIR/.env" line key value
  ENV_FILE_EXISTS=0
  ENV_REPO_URL_CONFIGURED=0
  GIT_REPO_URL="${GIT_REPO_URL:-}"
  GIT_BRANCH="${GIT_BRANCH:-main}"
  REPO_DIR="${REPO_DIR:-}"
  GIT_SSH_KEY="${GIT_SSH_KEY:-}"
  SYNC_SCHEDULE="${SYNC_SCHEDULE:-daily}"
  if [ -f "$env_file" ]; then
    ENV_FILE_EXISTS=1
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in ''|'#'*) continue ;; esac
      case "$line" in *=*) ;; *) warn "ignoring malformed .env line (no '=')"; continue ;; esac
      key="${line%%=*}"; value="${line#*=}"
      key="$(printf '%s' "$key" | tr -d '[:space:]')"
      # Strip optional surrounding quotes
      case "$value" in
        \"*\") value="${value#\"}"; value="${value%\"}" ;;
        \'*\') value="${value#\'}"; value="${value%\'}" ;;
      esac
      case "$key" in
        GIT_REPO_URL|GIT_BRANCH|REPO_DIR|GIT_SSH_KEY|SYNC_SCHEDULE|DRY_RUN)
          # Environment / make variables win over .env for DRY_RUN
          if [ "$key" = "DRY_RUN" ] && [ "${DRY_RUN:-0}" != "0" ]; then continue; fi
          if [ "$key" = "GIT_REPO_URL" ]; then ENV_REPO_URL_CONFIGURED=1; fi
          printf -v "$key" '%s' "$value" ;;
        *) warn "ignoring unknown .env key: $key" ;;
      esac
    done < "$env_file"
  fi
  [ -n "$REPO_DIR" ] || REPO_DIR="$PROJECT_DIR/.backup-repo"
  case "$REPO_DIR" in /*) ;; *) REPO_DIR="$PROJECT_DIR/$REPO_DIR" ;; esac
  REPO_DIR="$(realpath -m -- "$REPO_DIR")"
  export GIT_REPO_URL GIT_BRANCH REPO_DIR GIT_SSH_KEY SYNC_SCHEDULE ENV_FILE_EXISTS
}

require_backup_path() {
  case "$PROJECT_DIR/" in
    "$REPO_DIR/"*) die "REPO_DIR must not be the project directory or one of its parent directories" ;;
  esac
}

require_backup_checkout() {
  local root
  require_backup_path
  root="$(git -C "$REPO_DIR" rev-parse --show-toplevel 2>/dev/null)" \
    || die "backup checkout not found at $REPO_DIR — run: make backup-init"
  [ "$(realpath -m -- "$root")" = "$REPO_DIR" ] \
    || die "REPO_DIR must be the root of a separate backup checkout: $REPO_DIR"
}

backup_uses_origin() {
  [ -e "$REPO_DIR/.git" ] &&
    [ "$(git -C "$REPO_DIR" config --local --get backupSync.useOrigin 2>/dev/null || true)" = "true" ]
}

require_env() {
  load_env
  [ "$ENV_FILE_EXISTS" = "1" ] || die "backup is not configured: no .env found. Copy .env.example to .env and set GIT_REPO_URL to your private backup repository"
  if [ -n "${BACKUP_GIT_CONFIG:-}" ] || backup_uses_origin; then return; fi
  [ -n "${GIT_REPO_URL//[[:space:]]/}" ] || die "backup is not configured: GIT_REPO_URL is empty. Set it in .env to your private backup repository"
  [ "$GIT_REPO_URL" != "git@github.com:YOURNAME/rocky-sync-state.git" ] \
    || die "backup is not configured: replace the example GIT_REPO_URL in .env with your private backup repository"
  if [ "$ENV_REPO_URL_CONFIGURED" = "0" ]; then
    warn "GIT_REPO_URL is not set in .env; using the environment value"
  fi
}

git_ssh_env() {
  if [ -n "${GIT_SSH_KEY:-}" ]; then
    export GIT_SSH_COMMAND="ssh -i $GIT_SSH_KEY -o IdentitiesOnly=yes"
  fi
}

# --- machine identity ---------------------------------------------------
machine_hash() {
  local id path
  if [ "$#" -eq 0 ]; then
    set -- /etc/machine-id /var/lib/dbus/machine-id
  fi
  for path in "$@"; do
    [ -r "$path" ] || continue
    id="$(tr -d '[:space:]' < "$path")" || continue
    if [[ "$id" =~ ^[0-9a-f]{32}$ && "$id" != 00000000000000000000000000000000 ]]; then
      printf '%s' "$id" | sha256sum | cut -c1-12
      return
    fi
  done
  die "no usable machine ID in /etc/machine-id or /var/lib/dbus/machine-id.
Create a unique machine ID with: uuidgen | tr -d '-'
Ask your system administrator to place it in /etc/machine-id; do not replace a valid existing ID."
}

machine_config_file() {
  local hash
  hash="$(machine_hash)" || return 1
  printf '%s/config/machines/%s.yaml' "$REPO_DIR" "$hash"
}

require_machine_config() {
  local cfg
  require_backup_checkout
  cfg="$(machine_config_file)" || return 1
  if [ ! -f "$cfg" ]; then
    die "no config for this PC (machine-id hash $(machine_hash)).
Register it first:  make register-machine
Then edit:          $cfg"
  fi
  printf '%s' "$cfg"
}

# --- YAML config (documented subset, via python3 stdlib only) -----------
# cfg_get sync.dnf | cfg_bool sync.dnf | cfg_list dnf.extra_packages
_cfg() {
  local cfg
  require_tool python3
  cfg="$(machine_config_file)" || return 1
  python3 "$PROJECT_DIR/scripts/config.py" \
    --common "$PROJECT_DIR/config/common.yaml" \
    --machine "$cfg" "$@"
}
cfg_get()  { _cfg get "$1"; }
cfg_bool() { [ "$(_cfg get "$1")" = "true" ]; }
cfg_list() { _cfg list "$1"; }

section_enabled() { cfg_bool "sync.$1"; }

# State (exported lists) lives in the repo so it travels between PCs.
state_dir() { printf '%s/state' "$REPO_DIR"; }

ensure_state_dir() {
  local d; d="$(state_dir)/$1"
  if is_dry_run; then printf 'DRY-RUN: mkdir -p %s\n' "$d" >&2; else mkdir -p "$d"; fi
  printf '%s' "$d"
}

# write_file PATH  — content on stdin; honours DRY_RUN, backs up first
write_file() {
  local path="$1" tmp
  tmp="$(mktemp)"
  cat > "$tmp"
  if is_dry_run; then
    printf 'DRY-RUN: would write %s (%s bytes)\n' "$path" "$(wc -c < "$tmp")"
    rm -f "$tmp"; return 0
  fi
  mkdir -p "$(dirname "$path")"
  if [ -f "$path" ] && ! cmp -s "$tmp" "$path"; then backup_file "$path"; fi
  mv "$tmp" "$path"
  log "wrote $path"
}

backup_file() {
  local path="$1" dest
  dest="$PROJECT_DIR/backups/$(date '+%Y%m%d-%H%M%S')${path}"
  mkdir -p "$(dirname "$dest")"
  cp -a "$path" "$dest"
  log "backed up $path -> $dest"
}

# filter_excludes EXCLUDE_LIST_FILE — stdin lines minus exact matches
filter_excludes() {
  local excl="$1"
  if [ -s "$excl" ]; then grep -vxF -f "$excl" || true; else cat; fi
}

confirm() {
  # confirm "question" — auto-yes with YES=1 or non-tty (systemd timer)
  if [ "$YES" = "1" ] || [ ! -t 0 ]; then return 0; fi
  local reply
  printf '%s [y/N] ' "$1"; read -r reply
  case "$reply" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}
