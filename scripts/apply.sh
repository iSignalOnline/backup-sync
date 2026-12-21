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
if [ "$role" = "source" ]; then
  log "role=source for this PC: apply skipped"
  exit 0
fi

state="$(state_dir)"

# --- system layer via Ansible ------------------------------------------
if have ansible-playbook; then
  vars_file="$(mktemp)"; trap 'rm -f "$vars_file"' EXIT
  python3 "$PROJECT_DIR/scripts/config.py" \
    --common "$PROJECT_DIR/config/common.yaml" \
    --machine "$(machine_config_file)" dump-json > "$vars_file"

  ansible_args=(
    -i "localhost," -c local
    "$PROJECT_DIR/system/site.yml"
    -e "@$vars_file"
    -e "state_dir=$state"
    -e "repo_dir=$REPO_DIR"
  )
  log "Ansible check (what would change):"
  if is_dry_run; then
    ansible-playbook "${ansible_args[@]}" --check --diff --become --become-method=sudo \
      -e "ansible_become_flags=-n" || warn "Ansible check reported problems (see above)"
  else
    # sudo -n: never hang waiting for a password, especially from the timer.
    ansible-playbook "${ansible_args[@]}" --check --diff --become --become-method=sudo \
      -e "ansible_become_flags=-n" || warn "Ansible check reported problems (see above)"
    if confirm "Apply these system changes?"; then
      ansible-playbook "${ansible_args[@]}" --become --become-method=sudo \
        -e "ansible_become_flags=-n" \
        || die "Ansible apply failed — if this was a sudo password issue, run once by hand: sudo -v && make apply"
    else
      log "system apply skipped by user"
    fi
  fi
else
  warn "ansible-playbook not found, skipping system layer (run: make install-dep)"
fi

# --- dotfiles via chezmoi ------------------------------------------------
if section_enabled dotfiles && have chezmoi; then
  log "chezmoi diff (dotfiles):"
  run chezmoi --source="$REPO_DIR/dotfiles" diff
  if is_dry_run; then
    printf 'DRY-RUN: chezmoi --source=%s/dotfiles apply\n' "$REPO_DIR"
  elif confirm "Apply dotfiles with chezmoi?"; then
    chezmoi --source="$REPO_DIR/dotfiles" apply
  fi
fi

# --- Flatpak overrides ----------------------------------------------------
if section_enabled flatpak && [ -d "$state/flatpak/overrides" ]; then
  for f in "$state/flatpak/overrides"/*; do
    [ -e "$f" ] || continue
    dest="$HOME/.local/share/flatpak/overrides/$(basename "$f")"
    if is_dry_run; then
      printf 'DRY-RUN: install override %s -> %s\n' "$f" "$dest"
    else
      mkdir -p "$(dirname "$dest")"
      [ -f "$dest" ] && ! cmp -s "$f" "$dest" && backup_file "$dest"
      cp -a "$f" "$dest"
    fi
  done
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

log "apply complete"
