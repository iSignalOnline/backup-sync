#!/usr/bin/env bash
# Exercise backup Git operations against local repositories only.
set -euo pipefail

project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

mkdir -p "$tmp/project/scripts" "$tmp/project/config/machines" "$tmp/seed"
cp "$project/scripts/"{lib.sh,git-sync.sh,git-credential-backup-token.sh,register-machine.sh,config.py} "$tmp/project/scripts/"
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
config="$tmp/supplied-git-config"
url='https://dummy-token@backup.invalid/private.git'
git config --file "$config" remote.origin.url "$url"
git config --file "$config" remote.origin.pushurl "$url"
git config --file "$config" remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
git config --file "$config" branch.main.remote origin
git config --file "$config" branch.main.merge refs/heads/main
git config --file "$config" "url.$tmp/private.git.insteadOf" "$url"

credential="$(printf 'protocol=https\nhost=backup.invalid\nusername=dummy-token\n\n' |
  PATH="$tmp/project/scripts:$PATH" GIT_TERMINAL_PROMPT=0 git \
    -c credential.helper= -c credential.helper=backup-token.sh credential fill)"
[[ "$credential" == *$'username=x-access-token\npassword=dummy-token'* ]]
[ -z "$(printf 'username=dummy-token\n\n' | "$tmp/project/scripts/git-credential-backup-token.sh" store)" ]

if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config" 2>&1)"; then
  echo "missing .env was accepted" >&2; exit 1
fi
[[ "$output" == *"backup is not configured: no .env found"* ]]
printf 'GIT_BRANCH=main\n' > "$tmp/project/.env"
if output="$(make --no-print-directory -C "$tmp/project" backup-init DRY_RUN=1 2>&1)"; then
  echo "missing backup config was accepted" >&2; exit 1
fi
[[ "$output" == *"BACKUP_GIT_CONFIG=/path/to/config"* ]]

output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config" DRY_RUN=1)"
[[ "$output" == *"would import the Git config and verify read access"* ]]
[[ "$output" != *"dummy-token"* ]]
[[ "$output" != *$'\033['* ]]
[ ! -e "$backup" ]
if command -v script >/dev/null 2>&1; then
  output="$(TERM=xterm NO_COLOR= script -q -e -c "make --no-print-directory -C $tmp/project backup-init BACKUP_GIT_CONFIG=$config DRY_RUN=1" /dev/null)"
  [[ "$output" == *$'\033['* ]]
  output="$(TERM=xterm NO_COLOR=1 script -q -e -c "make --no-print-directory -C $tmp/project backup-init BACKUP_GIT_CONFIG=$config DRY_RUN=1" /dev/null)"
  [[ "$output" != *$'\033['* ]]
fi
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$tmp/missing-config" 2>&1)"; then
  echo "missing Git config was accepted" >&2; exit 1
fi
[[ "$output" == *"not a readable file"* ]]

bad_config="$tmp/bad-git-config"
: > "$bad_config"
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$bad_config" 2>&1)"; then
  echo "Git config without origin was accepted" >&2; exit 1
fi
[[ "$output" == *"HTTPS URL containing a token"* ]]
for bad_url in 'git@github.com:example/repo.git' 'https://github.com/example/repo.git' 'https://user:@github.com/example/repo.git'; do
  git config --file "$bad_config" remote.origin.url "$bad_url"
  if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$bad_config" 2>&1)"; then
    echo "non-token Git URL was accepted" >&2; exit 1
  fi
  [[ "$output" == *"HTTPS URL containing a token"* ]]
  [ ! -e "$backup" ]
done
git config --file "$bad_config" remote.origin.url "$url"
git config --file "$bad_config" --add remote.origin.url 'https://test:dummy-token@backup.invalid/other.git'
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$bad_config" 2>&1)"; then
  echo "multiple origin URLs were accepted" >&2; exit 1
fi
[[ "$output" == *"HTTPS URL containing a token"* && "$output" != *"dummy-token"* ]]
git config --file "$bad_config" --unset-all remote.origin.url
git config --file "$bad_config" remote.origin.url "$url"
git config --file "$bad_config" remote.origin.pushurl 'git@github.com:example/repo.git'
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$bad_config" 2>&1)"; then
  echo "non-token push URL was accepted" >&2; exit 1
fi
[[ "$output" == *"push URLs must do the same"* ]]
[ ! -e "$backup" ]

unreachable="$tmp/unreachable-config"
git config --file "$unreachable" remote.origin.url 'https://user:private-secret@127.0.0.1:1/repo.git'
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$unreachable" 2>&1)"; then
  echo "inaccessible origin was accepted" >&2; exit 1
fi
[[ "$output" == *"could not verify read access"* && "$output" != *"private-secret"* ]]
[ ! -e "$backup" ]

printf 'GIT_BRANCH=missing-branch\n' > "$tmp/project/.env"
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config" 2>&1)"; then
  echo "missing remote branch was accepted" >&2; exit 1
fi
[[ "$output" == *"could not verify read access"* ]]
[ ! -e "$backup" ]
printf 'GIT_BRANCH=main\n' > "$tmp/project/.env"

output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config" 2>&1)"
[[ "$output" == *"Verified read access to origin and branch main"* && "$output" != *"dummy-token"* ]]
[ "$(stat -c '%a' "$backup/.git/config")" = 600 ]
[ "$(git -C "$backup" rev-parse HEAD)" = "$initial" ]
if make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$config"; then
  echo "existing backup Git config was overwritten" >&2; exit 1
fi
git -C "$backup" config user.name test
git -C "$backup" config user.email test@example.invalid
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
[ "$(git -C "$backup" rev-parse HEAD)" = "$(git --git-dir="$tmp/private.git" rev-parse main)" ]
[ -f "$backup/state/from-other-pc" ]

printf 'changed\n' > "$backup/state/packages.txt"
missing_url='https://test:dummy-token@backup.invalid/missing.git'
git -C "$backup" config remote.origin.url "$missing_url"
git -C "$backup" config remote.origin.pushurl "$missing_url"
git -C "$backup" config "url.$tmp/missing.git.insteadOf" "$missing_url"
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "push to missing repository unexpectedly succeeded" >&2; exit 1
fi
retry_head="$(git -C "$backup" rev-parse HEAD)"
[ "$retry_head" != "$(git --git-dir="$tmp/private.git" rev-parse main)" ]
git -C "$backup" config remote.origin.url "$url"
git -C "$backup" config remote.origin.pushurl "$url"
"$tmp/project/scripts/git-sync.sh" push
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$retry_head" ]

git -C "$backup" add unrelated
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "unrelated staged change was accepted" >&2; exit 1
fi
git -C "$backup" restore --staged unrelated

printf 'GIT_BRANCH=main\nREPO_DIR=%s\n' "$tmp/project" > "$tmp/project/.env"
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "project directory was accepted as backup checkout" >&2; exit 1
fi
printf 'GIT_BRANCH=wrong\n' > "$tmp/project/.env"
if "$tmp/project/scripts/git-sync.sh" push; then
  echo "wrong backup branch was accepted" >&2; exit 1
fi

git -C "$backup" config --local --unset backupSync.useOrigin
printf 'GIT_BRANCH=main\n' > "$tmp/project/.env"
if output="$(make --no-print-directory -C "$tmp/project" backup-init 2>&1)"; then
  echo "unreviewed legacy origin was accepted" >&2; exit 1
fi
[[ "$output" == *"existing backup checkout requires migration"* ]]
git -C "$backup" config --local backupSync.useOrigin true
make --no-print-directory -C "$tmp/project" backup-init >/dev/null
printf 'backup Git integration checks passed\n'
