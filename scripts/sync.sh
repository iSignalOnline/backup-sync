#!/usr/bin/env bash
# Full sync: lock -> pull -> apply -> export -> commit+push.
# Safe to run from the systemd timer: no prompts when non-tty, sudo -n only.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

# Rotating log (keep last 5, ~1MB each) when not a dry run.
LOG_DIR="$PROJECT_DIR/logs"
if ! is_dry_run; then
  mkdir -p "$LOG_DIR"
  log_file="$LOG_DIR/sync.log"
  if [ -f "$log_file" ] && [ "$(wc -c < "$log_file")" -gt 1048576 ]; then
    for i in 4 3 2 1; do
      [ -f "$log_file.$i" ] && mv "$log_file.$i" "$log_file.$((i + 1))"
    done
    mv "$log_file" "$log_file.1"
  fi
  exec > >(tee -a "$log_file") 2>&1
fi

# Lock: two syncs must never run at once (timer + manual, two terminals...).
exec 9>"${TMPDIR:-/tmp}/rocky-sync.lock"
if ! flock -n 9; then
  die "another rocky-sync run is already in progress, exiting"
fi

require_env
require_backup_checkout
require_machine_config >/dev/null
log "sync starting for $(cfg_get machine_name) ($(machine_hash)), role=$(cfg_get role), DRY_RUN=$DRY_RUN"

"$PROJECT_DIR/scripts/git-sync.sh" pull
"$PROJECT_DIR/scripts/apply.sh"
"$PROJECT_DIR/scripts/export.sh"
"$PROJECT_DIR/scripts/git-sync.sh" push

log "sync complete"
