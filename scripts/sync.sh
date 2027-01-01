#!/usr/bin/env bash
# Sync, backup, or restore under a shared lock.
# Safe to run from the systemd timer: non-interactive sudo does not prompt.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

mode="${1:-sync}"
case "$mode" in
  sync|backup|restore) ;;
  *) die "usage: sync.sh [sync|backup|restore]" ;;
esac
[ "$#" -le 1 ] || die "usage: sync.sh [sync|backup|restore]"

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
log "$mode starting for $(cfg_get machine_name) ($(machine_hash)), role=$(cfg_get role), DRY_RUN=$DRY_RUN"

if [ "$mode" = "backup" ]; then
  printf -v recovery_repo '%q' "$REPO_DIR"
  printf -v recovery_push '%q' "$PROJECT_DIR/scripts/git-sync.sh"
  if ! git -C "$REPO_DIR" diff --cached --quiet; then
    die "backup checkout has staged changes; review them with:
  git -C $recovery_repo status --short
  git -C $recovery_repo diff --cached
To unstage all changes without deleting them, run:
  git -C $recovery_repo restore --staged -- :/
Then retry make backup and follow any further recovery instructions."
  fi
  changes="$(git -C "$REPO_DIR" status --porcelain --untracked-files=all -- config/machines state dotfiles state.yml)"
  [ -z "$changes" ] || die "backup data has uncommitted changes; review them with:
  git -C $recovery_repo status --short
  git -C $recovery_repo diff
Review untracked files listed by status separately.
After reviewing, to commit and push ALL pending backup data, run:
  $recovery_push push --include-report
Then retry make backup. This does not reset backup history."
fi
"$PROJECT_DIR/scripts/git-sync.sh" pull
if [ "$mode" = "backup" ] && ! is_dry_run; then
  local_head="$(git -C "$REPO_DIR" rev-parse HEAD)"
  remote_head="$(git -C "$REPO_DIR" rev-parse FETCH_HEAD)"
  [ "$local_head" = "$remote_head" ] \
    || die "backup checkout has unpublished commits; review them with:
  git -C $recovery_repo log --oneline FETCH_HEAD..HEAD
After reviewing, to push the commits, run:
  $recovery_push push --include-report
Then retry make backup. This does not reset backup history."
fi
case "$mode" in
  sync)
    "$PROJECT_DIR/scripts/apply.sh"
    "$PROJECT_DIR/scripts/export.sh"
    "$PROJECT_DIR/scripts/git-sync.sh" push
    ;;
  backup)
    "$PROJECT_DIR/scripts/export.sh" --ignore-role
    private_args=(backup --config "$PROJECT_DIR/config/private.yaml" --repo "$REPO_DIR" --project "$PROJECT_DIR")
    if is_dry_run; then private_args+=(--dry-run); fi
    python3 "$PROJECT_DIR/scripts/private-files.py" "${private_args[@]}"
    if is_dry_run; then
      log "DRY-RUN: would generate state.yml from the backup checkout before pushing"
    else
      [ ! -L "$REPO_DIR/state.yml" ] || die "refusing to overwrite state.yml symlink"
      [ ! -e "$REPO_DIR/state.yml" ] || [ -f "$REPO_DIR/state.yml" ] \
        || die "state.yml is not a regular file"
      if git -C "$REPO_DIR" check-ignore -q -- state.yml; then
        die "state.yml is ignored by Git; update the backup checkout ignore rules"
      else
        ignore_status=$?
        [ "$ignore_status" -eq 1 ] || die "could not check Git ignore rules for state.yml"
      fi
      report_tmp="$(mktemp)"
      trap 'rm -f -- "$report_tmp"' EXIT
      "$PROJECT_DIR/scripts/backup-state.sh" > "$report_tmp"
      mv -T -- "$report_tmp" "$REPO_DIR/state.yml"
      trap - EXIT
    fi
    "$PROJECT_DIR/scripts/git-sync.sh" push --include-report
    ;;
  restore)
    if section_enabled dnf; then
      if have dnf; then
        if is_dry_run; then
          printf 'DRY-RUN: sudo dnf check-update --refresh\n'
          printf 'DRY-RUN: sudo dnf upgrade --refresh -y\n'
        else
          sudo_args=()
          if [ ! -t 0 ]; then sudo_args+=(-n); fi
          update_status=0
          env -u SUDO_ASKPASS -u SUDO_ASKPASS_REQUIRE \
            sudo "${sudo_args[@]}" dnf check-update --refresh || update_status=$?
          case "$update_status" in
            0) log "No DNF updates available" ;;
            100)
              if confirm "Update installed DNF packages before restoring?"; then
                env -u SUDO_ASKPASS -u SUDO_ASKPASS_REQUIRE \
                  sudo "${sudo_args[@]}" dnf upgrade --refresh -y \
                  || die "DNF update failed; backup was not restored"
              else
                log "DNF update declined; continuing restore"
              fi
              ;;
            *) die "DNF update check failed; backup was not restored" ;;
          esac
        fi
      else
        warn "dnf not found, skipping system updates before restore"
      fi
    else
      log "DNF section disabled, skipping system updates before restore"
    fi
    "$PROJECT_DIR/scripts/apply.sh" --ignore-role
    private_args=(restore --config "$PROJECT_DIR/config/private.yaml" --repo "$REPO_DIR" --project "$PROJECT_DIR")
    if is_dry_run; then private_args+=(--dry-run); fi
    python3 "$PROJECT_DIR/scripts/private-files.py" "${private_args[@]}"
    ;;
esac

log "$mode complete"
