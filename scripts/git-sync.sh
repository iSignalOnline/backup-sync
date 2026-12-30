#!/usr/bin/env bash
# Synchronize the separate backup checkout with the configured repository.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_env
require_tool git
require_backup_path

cmd="${1:-}"
setup=0
case "$cmd" in
  init) setup=1; cmd=pull ;;
  pull|push) ;;
  *) die "usage: git-sync.sh init|pull|push" ;;
esac
include_report=0
if [ "$cmd" = "push" ] && [ "${2:-}" = "--include-report" ] && [ "$#" -eq 2 ]; then
  include_report=1
elif [ "$#" -ne 1 ]; then
  die "usage: git-sync.sh init|pull|push [--include-report]"
fi

if [ "$setup" = "1" ]; then
  log "Backup setup: the project code stays in this checkout."
  log "Backup data uses a separate checkout at: $REPO_DIR"
  log "Backup source: origin in the backup Git config (branch: $GIT_BRANCH)"
  log "This folder holds backup state, dotfiles and machine configurations."
  log "This command prepares or updates the folder; make sync backs up and restores enabled data."
  log "An empty remote is initialized with an initial commit."
fi

if [ -n "${BACKUP_GIT_CONFIG:-}" ]; then
  [ "$setup" = "1" ] || die "BACKUP_GIT_CONFIG is only supported with make backup-init"
  [ -r "$BACKUP_GIT_CONFIG" ] && [ -f "$BACKUP_GIT_CONFIG" ] \
    || die "the supplied backup Git config is not a readable file"
  if [ -e "$REPO_DIR" ] && { [ ! -d "$REPO_DIR" ] || [ -n "$(ls -A "$REPO_DIR")" ]; }; then
    die "$REPO_DIR already exists and is not empty; refusing to replace its Git config"
  fi
  if is_dry_run; then
    log "DRY-RUN: would import the Git config, verify origin, and initialize it if empty (branch: $GIT_BRANCH)"
    exit 0
  fi

  warn "credentials in the origin URL may be visible to other local users in Git process arguments"
  parent="$(dirname "$REPO_DIR")"
  mkdir -p "$parent"
  staging="$(mktemp -d "$parent/.backup-init.XXXXXXXX")"
  trap 'rm -rf -- "$staging"' EXIT
  git -C "$staging" init -q
  install -m 600 -- "$BACKUP_GIT_CONFIG" "$staging/.git/config"
  git -C "$staging" config --local backupSync.useOrigin true \
    || die "the supplied backup Git config is invalid"
  require_backup_origin "$staging"
  git check-ref-format --branch "$GIT_BRANCH" >/dev/null \
    || die "invalid backup branch name: $GIT_BRANCH"
  remote_status=0
  GIT_TERMINAL_PROMPT=0 git_backup -C "$staging" ls-remote --exit-code origin "refs/heads/$GIT_BRANCH" >/dev/null 2>&1 || remote_status=$?
  case "$remote_status" in
    0) ;;
    2)
      remote_status=0
      GIT_TERMINAL_PROMPT=0 git_backup -C "$staging" ls-remote --exit-code origin >/dev/null 2>&1 || remote_status=$?
      case "$remote_status" in
        0) die "branch '$GIT_BRANCH' was not found and the remote is not empty; set GIT_BRANCH to an existing branch" ;;
        2) ;;
        *) die "could not inspect the remote repository; check the Git config, token permissions and network" ;;
      esac
      fetch_url="$(git -C "$staging" remote get-url origin)" \
        || die "could not determine the origin fetch URL"
      push_url="$(git -C "$staging" remote get-url --push --all origin)" \
        || die "could not determine the origin push URL"
      [ "$fetch_url" = "$push_url" ] \
        || die "cannot initialize an empty remote when origin push and fetch URLs differ"
      if ! git -C "$staging" -c user.useConfigOnly=true var GIT_AUTHOR_IDENT >/dev/null 2>&1 ||
         ! git -C "$staging" -c user.useConfigOnly=true var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
        die "Git commit identity is missing. Add [user] name and email to the supplied Git config, or configure user.name and user.email globally; see README"
      fi
      log "Remote is empty; creating the initial commit on branch $GIT_BRANCH."
      git -C "$staging" symbolic-ref HEAD "refs/heads/$GIT_BRANCH"
      git -C "$staging" -c user.useConfigOnly=true commit --allow-empty -q -m "Initialize backup repository"
      GIT_TERMINAL_PROMPT=0 git_backup -C "$staging" push --quiet \
        "--force-with-lease=refs/heads/$GIT_BRANCH:" origin "HEAD:refs/heads/$GIT_BRANCH" >/dev/null 2>&1 \
        || die "could not initialize the empty remote; check token write permission and ensure the branch was not created concurrently"
      log "Created the initial backup commit."
      ;;
    *) die "could not verify read access to origin and branch '$GIT_BRANCH'; check the Git config, token permissions, branch and network" ;;
  esac
  log "Verified read access to origin and branch $GIT_BRANCH."
  if ! GIT_TERMINAL_PROMPT=0 git_backup -C "$staging" fetch --quiet origin "$GIT_BRANCH" >/dev/null 2>&1; then
    die "could not fetch origin branch '$GIT_BRANCH'; check the Git config, token permissions and network"
  fi
  git -C "$staging" checkout -q -B "$GIT_BRANCH" FETCH_HEAD
  if [ -d "$REPO_DIR" ]; then rmdir -- "$REPO_DIR"; fi
  mv -T -- "$staging" "$REPO_DIR"
  trap - EXIT
  log "prepared backup checkout at $REPO_DIR"
  exit 0
fi

[ -e "$REPO_DIR/.git" ] || die "backup checkout not found; run: make backup-init BACKUP_GIT_CONFIG=/path/to/config"
require_backup_checkout
backup_uses_origin || die "existing backup checkout requires migration: verify its origin and enable it as described in README"
require_backup_origin "$REPO_DIR"
branch="$(git -C "$REPO_DIR" symbolic-ref --quiet --short HEAD)" \
  || die "backup checkout has a detached HEAD"
[ "$branch" = "$GIT_BRANCH" ] \
  || die "backup checkout is on branch '$branch', expected '$GIT_BRANCH'"

if [ "$cmd" = "pull" ]; then
  if [ "$setup" = "1" ]; then
    log "Backup checkout already exists; updating it from the configured backup repository."
  fi
  if is_dry_run; then
    printf 'DRY-RUN: pull --rebase from configured backup URL, branch %s, in %s\n' "$GIT_BRANCH" "$REPO_DIR"
    exit 0
  fi
  if ! GIT_TERMINAL_PROMPT=0 git_backup -C "$REPO_DIR" pull --rebase origin "$GIT_BRANCH" >/dev/null 2>&1; then
    warn "backup pull failed; check the origin configuration, credentials, network and conflicts. Conflicted files:"
    git -C "$REPO_DIR" diff --name-only --diff-filter=U
    die "resolve the problem in $REPO_DIR, then retry. Nothing was forced."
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
  paths=(config/machines state dotfiles)
  if [ "$include_report" = 1 ]; then paths+=(state.yml); fi
  for path in "${paths[@]}"; do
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
  GIT_TERMINAL_PROMPT=0 git_backup -C "$REPO_DIR" push origin "HEAD:refs/heads/$GIT_BRANCH" >/dev/null 2>&1 \
    || die "backup push failed; check the origin configuration, token write permission and network"
  log "pushed backup"
fi
