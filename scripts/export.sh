#!/usr/bin/env bash
# Run every exporter. Each one self-skips if its section is disabled
# or its tool is absent.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

role="$(cfg_get role)"
if [ "$role" = "target" ] && [ "${1:-}" != "--ignore-role" ]; then
  log "role=target for this PC: export skipped"
  exit 0
fi

for s in export-dnf export-flatpak export-vscode export-extras export-system export-gnome export-browsers; do
  log "== $s =="
  if [ "$s" = "export-browsers" ] && [ "${1:-}" = "--ignore-role" ]; then
    "$PROJECT_DIR/scripts/$s.sh" --ignore-role
  else
    "$PROJECT_DIR/scripts/$s.sh"
  fi
done
log "export complete"
