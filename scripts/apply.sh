#!/usr/bin/env bash
# Apply repo state to this PC.
# System layer: Ansible locally, --check --diff shown before real apply.
# User layer: chezmoi, Flatpak overrides, VS Code extensions, dconf.
# Additive only — removals happen ONLY via dnf.absent_packages in config.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

role="$(cfg_get role)"
if [ "$role" = "source" ] && [ "${1:-}" != "--ignore-role" ]; then
  log "role=source for this PC: apply skipped"
  exit 0
fi

state="$(state_dir)"
target_home="$(realpath -e -- "$HOME")"
temporary_files=()
cleanup() {
  if [ "${#temporary_files[@]}" -gt 0 ]; then rm -f -- "${temporary_files[@]}"; fi
}
trap cleanup EXIT

apply_user_permissions() {
  local manifest="$1" base="$2" paths="$3" needs_privilege
  local args=("$PROJECT_DIR/scripts/permissions.py" user "$manifest" "$base" "$paths" "$BACKUP_OWNER")
  needs_privilege="$(python3 "${args[@]}" --action needs-privilege)"
  if [ "$needs_privilege" = "yes" ]; then
    local sudo_args=(-A)
    if [ ! -t 0 ]; then sudo_args+=(-n); fi
    sudo "${sudo_args[@]}" python3 "${args[@]}" --action apply
  else
    python3 "${args[@]}" --action apply
  fi
}

# --- system layer via Ansible ------------------------------------------
if have ansible-playbook; then
  vars_file="$(mktemp)"
  permissions_file="$(mktemp)"
  temporary_files+=("$vars_file" "$permissions_file")
  python3 "$PROJECT_DIR/scripts/config.py" \
    --common "$PROJECT_DIR/config/common.yaml" \
    --machine "$(machine_config_file)" dump-json > "$vars_file"
  python3 "$PROJECT_DIR/scripts/permissions.py" system "$vars_file" "$state" > "$permissions_file"

  ansible_args=(
    -i "localhost," -c local
    "$PROJECT_DIR/system/site.yml"
    -e "@$vars_file"
    -e "@$permissions_file"
    -e "state_dir=$state"
    -e "repo_dir=$REPO_DIR"
  )
  become_args=(--become --become-method=sudo)
  if [ -t 0 ]; then
    become_args+=(--ask-become-pass)
  else
    become_args+=(-e "ansible_become_flags=-n")
  fi

  log "Ansible check (what would change):"
  ansible-playbook "${ansible_args[@]}" --check --diff "${become_args[@]}" \
    || die "Ansible check failed; fix the error before applying system changes"
  if ! is_dry_run; then
    if confirm "Apply these system changes?"; then
      ansible-playbook "${ansible_args[@]}" "${become_args[@]}" \
        || die "Ansible apply failed; check the error above"
    else
      log "system apply skipped by user"
    fi
  fi
else
  warn "ansible-playbook not found, skipping system layer (run: make install-dep)"
fi

# --- dotfiles via chezmoi ------------------------------------------------
if section_enabled dotfiles && have chezmoi && dotfiles_source_available; then
  managed_paths="$(mktemp)"
  temporary_files+=("$managed_paths")
  chezmoi --source="$REPO_DIR/dotfiles" managed --include=files,dirs,symlinks \
    --path-style=relative -0 > "$managed_paths"
  log "dotfile permissions:"
  python3 "$PROJECT_DIR/scripts/permissions.py" user "$state/dotfiles-permissions.json" \
    "$target_home" "$managed_paths" "$BACKUP_OWNER" --action check
  log "chezmoi diff (dotfiles):"
  run chezmoi --source="$REPO_DIR/dotfiles" diff
  if is_dry_run; then
    printf 'DRY-RUN: chezmoi --source=%s/dotfiles apply\n' "$REPO_DIR"
  elif confirm "Apply dotfiles with chezmoi?"; then
    chezmoi --source="$REPO_DIR/dotfiles" apply
    apply_user_permissions "$state/dotfiles-permissions.json" "$target_home" "$managed_paths"
    python3 "$PROJECT_DIR/scripts/permissions.py" record-chezmoi \
      "$REPO_DIR/dotfiles" "$HOME" "$managed_paths" "$state/dotfiles-permissions.json"
  fi
fi

# --- Flatpak overrides ----------------------------------------------------
if section_enabled flatpak && [ -d "$state/flatpak/overrides" ]; then
  override_paths="$(mktemp)"
  temporary_files+=("$override_paths")
  python3 "$PROJECT_DIR/scripts/permissions.py" override-paths \
    "$state/flatpak/overrides" "$state/flatpak/override-permissions.json" > "$override_paths"
  override_base="$target_home/.local/share/flatpak/overrides"
  log "Flatpak override permissions:"
  python3 "$PROJECT_DIR/scripts/permissions.py" user "$state/flatpak/override-permissions.json" \
    "$override_base" "$override_paths" "$BACKUP_OWNER" --action check
  while IFS= read -r -d '' name; do
    f="$state/flatpak/overrides/$name"
    dest="$override_base/$name"
    if is_dry_run; then
      printf 'DRY-RUN: install override %s -> %s\n' "$f" "$dest"
    else
      mkdir -p "$(dirname "$dest")"
      [ ! -L "$dest" ] || die "refusing to overwrite Flatpak override symlink: $dest"
      if [ ! -f "$dest" ] || ! cmp -s "$f" "$dest"; then
        [ ! -f "$dest" ] || backup_file "$dest"
        cp -a "$f" "$dest"
      fi
    fi
  done < "$override_paths"
  if ! is_dry_run && [ -s "$override_paths" ]; then
    apply_user_permissions "$state/flatpak/override-permissions.json" "$override_base" "$override_paths"
  fi
fi

# --- VS Code extensions ---------------------------------------------------
if section_enabled vscode_extensions && have code && [ -f "$state/vscode/extensions.txt" ]; then
  while IFS= read -r ext; do
    [ -n "$ext" ] || continue
    run code --install-extension "$ext"
  done < "$state/vscode/extensions.txt"
fi

# --- GNOME settings ---------------------------------------------------------
if section_enabled gnome_settings && have dconf && [ -f "$state/gnome/dconf.ini" ]; then
  if is_dry_run; then
    printf 'DRY-RUN: dconf load / < %s\n' "$state/gnome/dconf.ini"
  elif confirm "Load GNOME settings from repo (dconf load /)?"; then
    dconf load / < "$state/gnome/dconf.ini"
  fi
fi

# --- browser settings and bookmarks ----------------------------------------
if section_enabled browsers && [ -d "$state/browsers" ]; then
  browser_args=(apply --common "$PROJECT_DIR/config/common.yaml" --machine "$(machine_config_file)"
    --repo "$REPO_DIR" --backups "$PROJECT_DIR/backups")
  browser_changes="$(python3 "$PROJECT_DIR/scripts/browsers.py" "${browser_args[@]}" --pending)"
  [ -z "$browser_changes" ] || printf '%s\n' "$browser_changes"
  if ! is_dry_run; then
    if [ -z "$browser_changes" ] || confirm "Restore browser settings and bookmarks?"; then
      python3 "$PROJECT_DIR/scripts/browsers.py" "${browser_args[@]}"
    fi
  fi
fi

log "apply complete"
