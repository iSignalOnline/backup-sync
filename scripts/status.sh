#!/usr/bin/env bash
# Show this PC, its config, and repo state. Read-only.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

"$PROJECT_DIR/scripts/detect-machine.sh"
printf '\n.env:       %s\n' "$([ "$ENV_FILE_EXISTS" = "1" ] && echo present || echo 'MISSING (copy .env.example to .env)')"
printf 'git repo:   %s\n' "$(backup_uses_origin && backup_origin_valid "$REPO_DIR" && echo configured || echo 'NOT SET')"
printf 'branch:     %s\n' "$GIT_BRANCH"
printf 'repo dir:   %s\n' "$REPO_DIR"
printf 'schedule:   %s\n' "$SYNC_SCHEDULE"

if [ -e "$REPO_DIR/.git" ] && have git; then
  printf '\nrepo status:\n'
  git -C "$REPO_DIR" status --short --branch || true
else
  printf '\nrepo: not a backup checkout yet (run make backup-init)\n'
fi

if have systemctl; then
  printf '\ntimer:\n'
  systemctl --user list-timers rocky-sync.timer --no-pager 2>/dev/null \
    || printf '  not installed (make install-systemd)\n'
fi
