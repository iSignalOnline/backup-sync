#!/usr/bin/env bash
# Export Flatpak remotes, apps (scope + origin) and per-app overrides.
# Runtimes are auto-pulled on install, so they are deliberately not listed.
# Flatpak's OSTree directories are never copied.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

if ! section_enabled flatpak; then log "flatpak section disabled, skipping"; exit 0; fi
if ! have flatpak; then warn "flatpak not found, skipping Flatpak export"; exit 0; fi

out="$(ensure_state_dir flatpak)"
tmp_excl="$(mktemp)"; trap 'rm -f "$tmp_excl"' EXIT
cfg_list flatpak.exclude_apps > "$tmp_excl"
permissions_paths="$(mktemp)"
permissions_json="$(mktemp)"
trap 'rm -f -- "$tmp_excl" "$permissions_paths" "$permissions_json"' EXIT

flatpak remotes --columns=name,url,options 2>/dev/null | write_file "$out/remotes.txt" || true

# Columns: installation, origin, application, branch
flatpak list --app --columns=installation,origin,application,branch 2>/dev/null \
  | filter_excludes "$tmp_excl" | write_file "$out/apps.txt" || true

# Per-app overrides (incl. Flatseal changes) are plain text files.
for base in "$HOME/.local/share/flatpak/overrides" /var/lib/flatpak/overrides; do
  [ -d "$base" ] || continue
  for f in "$base"/*; do
    [ -f "$f" ] || continue
    [ ! -L "$f" ] || die "not a regular Flatpak override file: $f"
    # shellcheck disable=SC2094 # write_file reads stdin to a temp file first; dest is in repo state
    write_file "$out/overrides/$(basename "$f")" < "$f"
    printf '%s\0%s\0' "$(basename "$f")" "$f" >> "$permissions_paths"
  done
done
python3 "$PROJECT_DIR/scripts/permissions.py" capture < "$permissions_paths" > "$permissions_json"
write_file "$out/override-permissions.json" < "$permissions_json"

# App data only for apps explicitly listed in flatpak.sync_app_data,
# always excluding cache directories.
while IFS= read -r app; do
  [ -n "$app" ] || continue
  src="$HOME/.var/app/$app"
  [ -d "$src" ] || { warn "no app data for $app, skipping"; continue; }
  dest="$out/app-data/$app"
  if is_dry_run; then
    printf 'DRY-RUN: rsync -a --exclude cache/ --exclude *cache*/ %s/ %s/\n' "$src" "$dest"
  else
    mkdir -p "$dest"
    if have rsync; then
      rsync -a --delete --exclude 'cache/' --exclude '*cache*/' "$src/" "$dest/"
    else
      warn "rsync not found; copying $app data without cache exclusion is unsafe, skipping"
    fi
  fi
done <<EOF
$(cfg_list flatpak.sync_app_data)
EOF

log "Flatpak export done -> $out"
