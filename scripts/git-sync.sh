#!/usr/bin/env bash
# Synchronize the separate backup checkout with the URL in .env.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_env
require_tool git
git_ssh_env
require_backup_path

cmd="${1:-}"
setup=0
case "$cmd" in
  init) setup=1; cmd=pull ;;
  pull|push) ;;
  *) die "usage: git-sync.sh init|pull|push" ;;
esac

if [ "$setup" = "1" ]; then
  log "Backup setup: the project code stays in this checkout."
  log "Backup data uses a separate checkout at: $REPO_DIR"
  log "Backup source: GIT_REPO_URL in .env (branch: $GIT_BRANCH)"
  log "This folder holds backup state, dotfiles and machine configurations."
  log "This command prepares or updates the folder; make sync backs up and restores enabled data."
fi

if [ "$cmd" = "pull" ] && [ ! -e "$REPO_DIR/.git" ]; then
  if [ -e "$REPO_DIR" ] && { [ ! -d "$REPO_DIR" ] || [ -n "$(ls -A "$REPO_DIR")" ]; }; then
    die "$REPO_DIR exists and is not an empty directory or backup checkout"
  fi
  if [ "$setup" = "1" ]; then
    log "No backup checkout found; this is a first-time clone of the private backup, not the project."
    log "Git will create the backup folder by cloning the private backup repository."
    log "If SSH asks about a host key fingerprint, verify it with the Git server before accepting."
  fi
  if is_dry_run; then
    printf 'DRY-RUN: clone configured backup URL, branch %s, into %s\n' "$GIT_BRANCH" "$REPO_DIR"
    exit 0
  fi
  git clone --branch "$GIT_BRANCH" -- "$GIT_REPO_URL" "$REPO_DIR"
  log "cloned backup checkout into $REPO_DIR"
  exit 0
fi

require_backup_checkout
branch="$(git -C "$REPO_DIR" symbolic-ref --quiet --short HEAD)" \
  || die "backup checkout has a detached HEAD"
[ "$branch" = "$GIT_BRANCH" ] \
  || die "backup checkout is on branch '$branch', expected '$GIT_BRANCH'"

if [ "$cmd" = "pull" ]; then
  if [ "$setup" = "1" ]; then
    log "Backup checkout already exists; updating it from the configured backup repository."
    log "If SSH asks about a host key fingerprint, verify it with the Git server before accepting."
  fi
  if is_dry_run; then
    printf 'DRY-RUN: pull --rebase from configured backup URL, branch %s, in %s\n' "$GIT_BRANCH" "$REPO_DIR"
    exit 0
  fi
  if ! git -C "$REPO_DIR" pull --rebase "$GIT_REPO_URL" "$GIT_BRANCH"; then
    warn "backup pull failed. Conflicted files:"
    git -C "$REPO_DIR" diff --name-only --diff-filter=U
    die "resolve the problem in $REPO_DIR, then re-run make sync. Nothing was forced."
  fi
  log "backup checkout up to date"
else
  if is_dry_run; then
    printf 'DRY-RUN: stage backup data, commit if changed, and push to configured backup URL, branch %s\n' "$GIT_BRANCH"
    git -C "$REPO_DIR" status --short
    exit 0
  fi
  git -C "$REPO_DIR" diff --cached --quiet \
    || die "backup checkout has staged changes; review and commit or unstage them before syncing"
  for path in config/machines state dotfiles; do
    status="$(git -C "$REPO_DIR" status --porcelain --untracked-files=all -- "$path")"
    if [ -n "$status" ]; then
      git -C "$REPO_DIR" add -A -- "$path"
    fi
  done
  if ! git -C "$REPO_DIR" diff --cached --quiet; then
    name="$(cfg_get machine_name)"
    git -C "$REPO_DIR" commit -m "sync from $name ($(machine_hash)) $(date '+%Y-%m-%d %H:%M')"
  else
    log "no new backup changes to commit"
  fi
  git -C "$REPO_DIR" push "$GIT_REPO_URL" "HEAD:refs/heads/$GIT_BRANCH"
  log "pushed backup"
fi
