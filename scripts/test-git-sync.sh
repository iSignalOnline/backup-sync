#!/usr/bin/env bash
# Exercise backup Git operations against local repositories only.
set -euo pipefail

project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
unset GIT_REPO_URL

mkdir -p "$tmp/project/scripts" "$tmp/project/config/machines" "$tmp/seed"
cp "$project/scripts/"{lib.sh,git-sync.sh,register-machine.sh,config.py} "$tmp/project/scripts/"
cp "$project/Makefile" "$tmp/project/"
cp "$project/config/common.yaml" "$tmp/project/config/"
cp "$project/config/machines/example.yaml" "$tmp/project/config/machines/"

git init -q -b main "$tmp/seed"
git -C "$tmp/seed" config user.name test
git -C "$tmp/seed" config user.email test@example.invalid
printf 'private backup\n' > "$tmp/seed/README"
git -C "$tmp/seed" add README
git -C "$tmp/seed" commit -qm initial
git clone -q --bare "$tmp/seed" "$tmp/private.git"
git clone -q --bare "$tmp/seed" "$tmp/decoy.git"
initial="$(git -C "$tmp/seed" rev-parse HEAD)"

backup="$tmp/project/.backup-repo"
if output="$(make --no-print-directory -C "$tmp/project" backup-init DRY_RUN=1 2>&1)"; then
  echo "missing .env was accepted" >&2; exit 1
fi
[[ "$output" == *"backup is not configured: no .env found"* ]]
: > "$tmp/project/.env"
if output="$(make --no-print-directory -C "$tmp/project" backup-init DRY_RUN=1 2>&1)"; then
  echo "empty .env was accepted" >&2; exit 1
fi
[[ "$output" == *"backup is not configured: GIT_REPO_URL is empty"* ]]
output="$(GIT_REPO_URL="$tmp/private.git" make --no-print-directory -C "$tmp/project" backup-init DRY_RUN=1 2>&1)"
[[ "$output" == *"GIT_REPO_URL is not set in .env; using the environment value"* ]]
printf 'GIT_REPO_URL=   \n' > "$tmp/project/.env"
if output="$(make --no-print-directory -C "$tmp/project" backup-init DRY_RUN=1 2>&1)"; then
  echo "blank backup URL was accepted" >&2; exit 1
fi
[[ "$output" == *"backup is not configured: GIT_REPO_URL is empty"* ]]
printf 'GIT_REPO_URL=git@github.com:YOURNAME/rocky-sync-state.git\n' > "$tmp/project/.env"
if output="$(make --no-print-directory -C "$tmp/project" backup-init DRY_RUN=1 2>&1)"; then
  echo "example backup URL was accepted" >&2; exit 1
fi
[[ "$output" == *"replace the example GIT_REPO_URL"* ]]

printf 'GIT_REPO_URL=ssh://user:secret@example.invalid/repo\nGIT_BRANCH=main\n' > "$tmp/project/.env"
output="$(make --no-print-directory -C "$tmp/project" backup-init DRY_RUN=1)"
[[ "$output" == *"separate checkout at: $backup"* ]]
[[ "$output" == *"first-time clone of the private backup"* ]]
[[ "$output" == *"Git will create the backup folder"* ]]
[[ "$output" == *"make sync backs up and restores enabled data"* ]]
[[ "$output" == *"verify it with the Git server before accepting"* ]]
[[ "$output" == *"DRY-RUN:"* ]]
[[ "$output" != *"secret"* ]]
[[ "$output" != *$'\033['* ]]
[ ! -e "$backup" ]

if command -v script >/dev/null 2>&1; then
  output="$(TERM=xterm NO_COLOR= script -q -e -c "make --no-print-directory -C $tmp/project backup-init DRY_RUN=1" /dev/null)"
  [[ "$output" == *$'\033['* ]]
  output="$(TERM=xterm NO_COLOR=1 script -q -e -c "make --no-print-directory -C $tmp/project backup-init DRY_RUN=1" /dev/null)"
  [[ "$output" != *$'\033['* ]]
fi

printf 'GIT_REPO_URL=%s\nGIT_BRANCH=main\n' "$tmp/private.git" > "$tmp/project/.env"
output="$(make --no-print-directory -C "$tmp/project" backup-init)"
[[ "$output" == *"first-time clone of the private backup"* ]]
git -C "$backup" config user.name test
git -C "$backup" config user.email test@example.invalid
git -C "$backup" remote set-url origin "$tmp/decoy.git"
"$tmp/project/scripts/register-machine.sh"
mkdir -p "$backup/state" "$backup/dotfiles"
printf 'packages\n' > "$backup/state/packages.txt"
printf 'dotfile\n' > "$backup/dotfiles/dot_example"
printf 'not backup data\n' > "$backup/unrelated"
"$tmp/project/scripts/git-sync.sh" push
private_head="$(git --git-dir="$tmp/private.git" rev-parse main)"
[ "$private_head" != "$initial" ]
[ "$(git --git-dir="$tmp/decoy.git" rev-parse main)" = "$initial" ]
git --git-dir="$tmp/private.git" cat-file -e main:state/packages.txt
git --git-dir="$tmp/private.git" cat-file -e main:dotfiles/dot_example
if git --git-dir="$tmp/private.git" cat-file -e main:unrelated 2>/dev/null; then
  echo "unrelated file was committed" >&2; exit 1
fi

git -C "$tmp/seed" pull -q "$tmp/private.git" main
printf 'from another PC\n' > "$tmp/seed/state/from-other-pc"
git -C "$tmp/seed" add state/from-other-pc
git -C "$tmp/seed" commit -qm 'another PC'
git -C "$tmp/seed" push -q "$tmp/private.git" main
output="$(make --no-print-directory -C "$tmp/project" backup-init)"
[[ "$output" == *"Backup checkout already exists; updating it"* ]]
[[ "$output" == *"verify it with the Git server before accepting"* ]]
[ "$(git -C "$backup" rev-parse HEAD)" = "$(git --git-dir="$tmp/private.git" rev-parse main)" ]
[ -f "$backup/state/from-other-pc" ]

printf 'changed\n' > "$backup/state/packages.txt"
printf 'GIT_REPO_URL=%s\nGIT_BRANCH=main\n' "$tmp/missing.git" > "$tmp/project/.env"
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "push to missing repository unexpectedly succeeded" >&2; exit 1
fi
retry_head="$(git -C "$backup" rev-parse HEAD)"
[ "$retry_head" != "$(git --git-dir="$tmp/private.git" rev-parse main)" ]
printf 'GIT_REPO_URL=%s\nGIT_BRANCH=main\n' "$tmp/private.git" > "$tmp/project/.env"
"$tmp/project/scripts/git-sync.sh" push
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$retry_head" ]

git -C "$backup" add unrelated
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "unrelated staged change was accepted" >&2; exit 1
fi
git -C "$backup" restore --staged unrelated

printf 'GIT_REPO_URL=%s\nGIT_BRANCH=main\nREPO_DIR=%s\n' "$tmp/private.git" "$tmp/project" > "$tmp/project/.env"
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "project directory was accepted as backup checkout" >&2; exit 1
fi
printf 'GIT_REPO_URL=%s\nGIT_BRANCH=wrong\n' "$tmp/private.git" > "$tmp/project/.env"
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "wrong backup branch was accepted" >&2; exit 1
fi

config="$tmp/supplied-git-config"
git config --file "$config" remote.origin.url "$tmp/private.git"
git config --file "$config" remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
git config --file "$config" branch.main.remote origin
git config --file "$config" branch.main.merge refs/heads/main
config_backup="$tmp/config-backup"
printf 'GIT_REPO_URL=\nGIT_BRANCH=main\nREPO_DIR=%s\n' "$config_backup" > "$tmp/project/.env"
output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config" DRY_RUN=1)"
[[ "$output" == *"would import the Git config and verify read access"* ]]
[ ! -e "$config_backup" ]

if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$tmp/missing-config" 2>&1)"; then
  echo "missing Git config was accepted" >&2; exit 1
fi
[[ "$output" == *"not a readable file"* ]]
[ ! -e "$config_backup" ]

empty_config="$tmp/empty-git-config"
: > "$empty_config"
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$empty_config" 2>&1)"; then
  echo "Git config without origin was accepted" >&2; exit 1
fi
[[ "$output" == *"has no origin URL"* ]]
[ ! -e "$config_backup" ]

bad_config="$tmp/bad-git-config"
git config --file "$bad_config" remote.origin.url "$tmp/private-secret-missing.git"
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$bad_config" 2>&1)"; then
  echo "inaccessible origin was accepted" >&2; exit 1
fi
[[ "$output" == *"could not verify read access"* ]]
[[ "$output" != *"private-secret"* ]]
[ ! -e "$config_backup" ]

printf 'GIT_REPO_URL=\nGIT_BRANCH=missing-branch\nREPO_DIR=%s\n' "$config_backup" > "$tmp/project/.env"
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config" 2>&1)"; then
  echo "missing remote branch was accepted" >&2; exit 1
fi
[[ "$output" == *"could not verify read access"* ]]
[ ! -e "$config_backup" ]
printf 'GIT_REPO_URL=\nGIT_BRANCH=main\nREPO_DIR=%s\n' "$config_backup" > "$tmp/project/.env"

output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config")"
[[ "$output" == *"Verified read access to origin and branch main"* ]]
[ "$(stat -c '%a' "$config_backup/.git/config")" = 600 ]
[ "$(git -C "$config_backup" rev-parse HEAD)" = "$(git --git-dir="$tmp/private.git" rev-parse main)" ]
if make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config"; then
  echo "existing backup Git config was overwritten" >&2; exit 1
fi
git -C "$config_backup" config user.name test
git -C "$config_backup" config user.email test@example.invalid
"$tmp/project/scripts/register-machine.sh"
printf 'from config origin\n' > "$config_backup/state/from-config"
"$tmp/project/scripts/git-sync.sh" push
git --git-dir="$tmp/private.git" cat-file -e main:state/from-config
output="$(make --no-print-directory -C "$tmp/project" backup-init)"
[[ "$output" == *"Backup checkout already exists; updating it"* ]]
printf 'backup Git integration checks passed\n'
