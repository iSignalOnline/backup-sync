#!/usr/bin/env bash
# Install/remove a systemd USER timer that runs `make sync` on a schedule.
# No root needed for the timer. System-level Ansible parts use sudo -n
# inside apply.sh, so a timer run never hangs on a password prompt.
# Usage: install-systemd.sh install|uninstall   (DRY_RUN=1 previews)
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

cmd="${1:-install}"
unit_dir="$HOME/.config/systemd/user"
service="$unit_dir/rocky-sync.service"
timer="$unit_dir/rocky-sync.timer"

case "$cmd" in
  install)
    schedule="${SYNC_SCHEDULE:-daily}"
    log "installing systemd user timer (schedule: $schedule)"
    if is_dry_run; then
      printf 'DRY-RUN: would write %s:\n' "$service"
      cat <<EOF
[Unit]
Description=rocky-sync: sync this PC with the private git repo
After=network-online.target

[Service]
Type=oneshot
WorkingDirectory=$PROJECT_DIR
Environment=YES=1
ExecStart=/usr/bin/make -C $PROJECT_DIR sync
EOF
      printf 'DRY-RUN: would write %s:\n' "$timer"
      cat <<EOF
[Unit]
Description=Run rocky-sync on a schedule

[Timer]
OnCalendar=$schedule
Persistent=true
RandomizedDelaySec=15min

[Install]
WantedBy=timers.target
EOF
      printf 'DRY-RUN: systemctl --user daemon-reload\n'
      printf 'DRY-RUN: systemctl --user enable --now rocky-sync.timer\n'
      printf 'DRY-RUN: systemctl --user list-timers rocky-sync.timer\n'
      exit 0
    fi
    require_tool systemctl
    mkdir -p "$unit_dir"
    write_file "$service" <<EOF
[Unit]
Description=rocky-sync: sync this PC with the private git repo
After=network-online.target

[Service]
Type=oneshot
WorkingDirectory=$PROJECT_DIR
Environment=YES=1
ExecStart=/usr/bin/make -C $PROJECT_DIR sync
EOF
    write_file "$timer" <<EOF
[Unit]
Description=Run rocky-sync on a schedule

[Timer]
OnCalendar=$schedule
Persistent=true
RandomizedDelaySec=15min

[Install]
WantedBy=timers.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now rocky-sync.timer
    systemctl --user list-timers rocky-sync.timer --no-pager || true
    log "timer installed. Note: for it to run while you are logged out,"
    log "enable lingering once:  sudo loginctl enable-linger \$USER"
    ;;
  uninstall)
    if is_dry_run; then
      printf 'DRY-RUN: systemctl --user disable --now rocky-sync.timer\n'
      printf 'DRY-RUN: rm -f %s %s\n' "$service" "$timer"
      printf 'DRY-RUN: systemctl --user daemon-reload\n'
      exit 0
    fi
    require_tool systemctl
    systemctl --user disable --now rocky-sync.timer || true
    rm -f "$service" "$timer"
    systemctl --user daemon-reload
    log "timer removed"
    ;;
  *)
    die "usage: install-systemd.sh install|uninstall" ;;
esac
