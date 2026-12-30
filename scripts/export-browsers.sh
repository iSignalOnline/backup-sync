#!/usr/bin/env bash
# Export browser settings, bookmarks and extension lists (Chrome, Edge,
# Firefox, Tor Browser). Never passwords, cookies or history.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

if ! section_enabled browsers; then log "browsers section disabled, skipping"; exit 0; fi

role="$(cfg_get role)"
if [ "${1:-}" = "--ignore-role" ]; then role=source; fi
args=(export --common "$PROJECT_DIR/config/common.yaml" --machine "$(machine_config_file)"
  --repo "$REPO_DIR" --backups "$PROJECT_DIR/backups" --role "$role")
if is_dry_run; then args+=(--dry-run); fi
python3 "$PROJECT_DIR/scripts/browsers.py" "${args[@]}"

log "browser export done"
