#!/usr/bin/env bash
# Reset the default backup checkout and replace its remote branch history.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

load_env
REPO_DIR="$PROJECT_DIR/.backup-repo"
[ ! -L "$REPO_DIR" ] || die "refusing to reset a symlinked backup directory"
require_backup_checkout
[ ! -L "$REPO_DIR/config" ] && [ ! -L "$REPO_DIR/config/machines" ] \
  || die "refusing to reset with symlinked machine config directories"
backup_uses_origin || die "backup checkout requires origin migration; see README"
require_backup_origin "$REPO_DIR"
branch="$(git -C "$REPO_DIR" symbolic-ref --quiet --short HEAD)" \
  || die "backup checkout has a detached HEAD"
[ "$branch" = "$GIT_BRANCH" ] || die "backup checkout is on branch '$branch', expected '$GIT_BRANCH'"
git -C "$REPO_DIR" diff --cached --quiet \
  || die "backup checkout has staged changes; review and commit or unstage them before resetting"
fetch_url="$(git -C "$REPO_DIR" remote get-url origin)" \
  || die "could not determine the backup origin"
push_url="$(git -C "$REPO_DIR" remote get-url --push --all origin)" \
  || die "could not determine the backup push destination"
[ "$fetch_url" = "$push_url" ] \
  || die "backup reset requires exactly one push destination matching the fetch destination"

exec 9>"${TMPDIR:-/tmp}/rocky-sync.lock"
flock -n 9 || die "another rocky-sync run is already in progress"

manifest="$(mktemp)"
index_file="$(mktemp)"
trap 'rm -f "$manifest" "$index_file" "$index_file.lock"' EXIT
cd "$REPO_DIR"
find . -mindepth 1 -path './.git' -prune -o -print0 > "$manifest" \
  || die "could not list backup files"
mapfile -d '' -t paths < "$manifest"

delete=()
configs=()
for ((i=${#paths[@]}-1; i>=0; i--)); do
  path="${paths[i]}"
  case "$path" in
    ./config|./config/machines)
      if [ -d "$path" ] && [ ! -L "$path" ]; then continue; fi ;;
    ./config/machines/*.yaml)
      if [ "${path%/*}" = "./config/machines" ] && [ ! -d "$path" ]; then
        configs+=("${path#./}")
        continue
      fi ;;
  esac
  delete+=("$path")
done

[ "${#configs[@]}" -gt 0 ] || die "no machine YAML configs found; refusing to reset the backup"

log "Machine configs to keep:"
printf '  %q\n' "${configs[@]}"
if [ "${#delete[@]}" -gt 0 ]; then
  log "Local backup paths to delete from $REPO_DIR:"
  printf '  %q\n' "${delete[@]}"
fi
warn "Remote branch '$GIT_BRANCH' will be replaced with a new parentless commit containing only these configs."
warn "Previous history may remain in other branches, clones, reflogs or hosting-provider caches."
if is_dry_run; then exit 0; fi
[ -t 0 ] || die "interactive confirmation required to replace remote history"
read -r -p "Type RESET to delete local files and replace remote branch history: " answer \
  || die "reset cancelled"
[ "$answer" = "RESET" ] || die "reset cancelled"
[ "$(git symbolic-ref --quiet --short HEAD)" = "$branch" ] \
  || die "backup branch changed; reset cancelled"
git diff --cached --quiet || die "backup index changed; reset cancelled"

remote_status=0
remote_ref="$(GIT_TERMINAL_PROMPT=0 git_backup ls-remote --exit-code origin "refs/heads/$GIT_BRANCH" 2>/dev/null)" \
  || remote_status=$?
case "$remote_status" in
  0) remote_oid="${remote_ref%%$'\t'*}" ;;
  2) remote_oid="" ;;
  *) die "could not inspect the remote branch; check credentials and network" ;;
esac
old_head="$(git rev-parse --verify HEAD)" || die "could not read local backup HEAD"
rm -- "$index_file"
GIT_INDEX_FILE="$index_file" git read-tree --empty
GIT_INDEX_FILE="$index_file" git add -f -- "${configs[@]}"
tree="$(GIT_INDEX_FILE="$index_file" git write-tree)"
new_head="$(git commit-tree "$tree" -m "Reset backup repository")" \
  || die "could not create reset commit; check Git user.name and user.email"
if ! GIT_TERMINAL_PROMPT=0 git_backup push --quiet \
    "--force-with-lease=refs/heads/$GIT_BRANCH:$remote_oid" \
    origin "$new_head:refs/heads/$GIT_BRANCH" >/dev/null 2>&1; then
  die "remote reset failed; branch may have changed, or credentials or network may be invalid. Local backup files were not deleted"
fi
if [ "$(git symbolic-ref --quiet --short HEAD)" != "$branch" ] || ! git diff --cached --quiet; then
  die "remote reset succeeded, but local branch or index changed; local backup files were not deleted. Reconcile the checkout before syncing"
fi
if ! git update-ref "refs/heads/$GIT_BRANCH" "$new_head" "$old_head"; then
  die "remote reset succeeded, but local branch changed; local backup files were not deleted. Reconcile the checkout before syncing"
fi
if ! git read-tree "$new_head"; then
  die "remote and local branch were reset, but the local Git index could not be updated; local backup files were not deleted"
fi

for path in "${delete[@]}"; do
  if [ -d "$path" ] && [ ! -L "$path" ]; then
    rmdir -- "$path" || die "remote reset succeeded, but failed to remove local path: $path"
  else
    rm -- "$path" || die "remote reset succeeded, but failed to remove local path: $path"
  fi
done
log "local backup and remote branch reset to machine configs"
