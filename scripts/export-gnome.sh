#!/usr/bin/env bash
# Export GNOME settings (dconf dump, host-specific keys pruned) and
# refresh chezmoi-managed dotfiles. Caches are never included.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

out="$(ensure_state_dir gnome)"

if section_enabled gnome_settings; then
  if have dconf; then
    # Prune keys that are per-machine / per-display / recent-files noise.
    dconf dump / 2>/dev/null \
      | grep -v -E 'recent-files|last-(folder|file)|window-(position|size)|monitor|display|hostname' \
      | write_file "$out/dconf.ini" || true
  else
    warn "dconf not found, skipping GNOME settings export"
  fi
fi

if section_enabled dotfiles; then
  if ! have chezmoi; then
    warn "chezmoi not found, skipping dotfiles export (run: make install-dep)"
  else
    [ -f "$PROJECT_DIR/config/dotfiles.yaml" ] \
      || die "global dotfile list not found: $PROJECT_DIR/config/dotfiles.yaml"
    [ -n "$(python3 "$PROJECT_DIR/scripts/config.py" \
      --common "$PROJECT_DIR/config/dotfiles.yaml" get files)" ] \
      || die "global dotfile list must contain a files list"
    configured_files="$(python3 "$PROJECT_DIR/scripts/config.py" \
      --common "$PROJECT_DIR/config/dotfiles.yaml" list files)"
    managed_paths="$(mktemp)"
    permissions_paths="$(mktemp)"
    permissions_json="$(mktemp)"
    trap 'rm -f -- "$managed_paths" "$permissions_paths" "$permissions_json"' EXIT
    if dotfiles_source_available; then
      chezmoi --source="$REPO_DIR/dotfiles" managed --include=files,dirs,symlinks \
        --path-style=relative -0 > "$managed_paths"
    fi

    target_home="$(realpath -e -- "$HOME")"
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      case "$entry" in
        "~/"*) candidate="$target_home/${entry#\~/}" ;;
        /*) candidate="$entry" ;;
        *) candidate="$target_home/$entry" ;;
      esac
      candidate="$(realpath -sm -- "$candidate")"
      case "$candidate" in
        "$target_home/"*) relative="${candidate#"$target_home/"}" ;;
        *) die "configured dotfile must be inside HOME: $entry" ;;
      esac
      lower="/${relative,,}"
      case "$lower/" in
        */.cache/*|*/cache/*|*/caches/*|*/.ssh/*|*/.gnupg/*|*/keyrings/*|\
        */.mozilla/firefox/*|*/google-chrome/*|*/chromium/*|*/microsoft-edge/*)
          die "configured dotfile is in a sensitive or cache directory: $entry" ;;
      esac
      case "${lower##*/}" in
        *password*|*credential*|*secret*|*token*|*cookie*|*history*|*.key|*.pem|id_rsa*|id_ed25519*)
          die "configured dotfile has a sensitive filename: $entry" ;;
      esac
      if [ ! -e "$candidate" ] && [ ! -L "$candidate" ]; then
        warn "configured dotfile does not exist, skipping: $entry"
        continue
      fi
      [ -f "$candidate" ] && [ ! -L "$candidate" ] \
        || die "configured dotfile must be a regular file, not a directory or symlink: $entry"
      [ "$(realpath -e -- "$candidate")" = "$candidate" ] \
        || die "configured dotfile must not traverse symlinks: $entry"
      if grep -Fzx -- "$relative" "$managed_paths" >/dev/null; then
        continue
      else
        result=$?
        [ "$result" = 1 ] || die "could not inspect managed dotfiles"
      fi
      run chezmoi --source="$REPO_DIR/dotfiles" --no-tty add --secrets=error "$candidate"
      if is_dry_run; then
        printf '%s\0' "$relative" >> "$managed_paths"
      else
        chezmoi --source="$REPO_DIR/dotfiles" managed --include=files,dirs,symlinks \
          --path-style=relative -0 > "$managed_paths"
        grep -Fzx -- "$relative" "$managed_paths" >/dev/null \
          || die "configured dotfile was not added to chezmoi (it may be ignored): $entry"
      fi
    done <<< "$configured_files"

    if [ -d "$REPO_DIR/dotfiles" ]; then
      run chezmoi --source="$REPO_DIR/dotfiles" re-add
      chezmoi --source="$REPO_DIR/dotfiles" managed --include=files,dirs,symlinks \
        --path-style=relative -0 > "$managed_paths"
      while IFS= read -r -d '' path; do
        printf '%s\0%s\0' "$path" "$HOME/$path" >> "$permissions_paths"
      done < "$managed_paths"
      python3 "$PROJECT_DIR/scripts/permissions.py" capture < "$permissions_paths" > "$permissions_json"
      write_file "$(state_dir)/dotfiles-permissions.json" < "$permissions_json"
    fi
  fi
fi

log "GNOME/dotfiles export done"
