#!/usr/bin/env bash
# Register this PC: create config/machines/<machine-id-hash>.yaml from the
# example. MACHINE_NAME=name overrides the default (hostname).
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_env
require_backup_checkout

cfg="$(machine_config_file)"
example="$PROJECT_DIR/config/machines/example.yaml"
[ -f "$example" ] || die "example config not found: $example"

if [ -f "$cfg" ]; then
  log "this PC is already registered: $cfg"
  exit 0
fi

name="${MACHINE_NAME:-$(hostname -s 2>/dev/null || echo my-pc)}"
if is_dry_run; then
  printf 'DRY-RUN: would create %s (machine_name: %s)\n' "$cfg" "$name"
  exit 0
fi
mkdir -p "$(dirname "$cfg")"
sed "s/^machine_name:.*/machine_name: $name/" "$example" > "$cfg"
log "registered this PC as '$name'"
log "now edit your config: $cfg"
log "then commit it so the other PC knows about this one (make sync does this)"
