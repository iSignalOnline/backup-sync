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
  if have chezmoi; then
    # Re-add already-managed files so edits on this PC flow into the repo.
    # New files are added deliberately by you:  chezmoi add ~/.config/foo
    # Secrets must be age/GPG-encrypted via chezmoi, never plain text.
    run chezmoi --source="$REPO_DIR/dotfiles" re-add
  else
    warn "chezmoi not found, skipping dotfiles export (run: make install-dep)"
  fi
fi

log "GNOME/dotfiles export done"
