#!/usr/bin/env bash
# Exercise backup Git operations against local repositories only.
set -euo pipefail

project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

mkdir -p "$tmp/project/scripts" "$tmp/project/config/machines" "$tmp/seed"
cp "$project/scripts/"{lib.sh,sync.sh,git-sync.sh,git-credential-backup-token.sh,register-machine.sh,config.py,private-files.py,backup-state.sh,backup-state.py} "$tmp/project/scripts/"
cp "$project/Makefile" "$tmp/project/"
cp "$project/config/common.yaml" "$tmp/project/config/"
cp "$project/config/private.yaml" "$tmp/project/config/"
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
[[ "$output" == *"would import the Git config, verify origin, and initialize it if empty"* ]]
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
[[ "$output" == *"remote is not empty"* ]]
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

# Replace machine-changing scripts with controlled fixtures while exercising real Git.
cat > "$tmp/project/scripts/apply.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'apply %s\n' "$*" >> "$WORKFLOW_CALLS"
EOF
cat > "$tmp/project/scripts/export.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'export %s\n' "$*" >> "$WORKFLOW_CALLS"
if [ "$DRY_RUN" != 1 ]; then printf '%s\n' "${EXPORT_TEST_VALUE:-current PC}" > "$REPO_DIR/state/from-current-pc"; fi
exit "${EXPORT_TEST_EXIT:-0}"
EOF
chmod +x "$tmp/project/scripts/apply.sh" "$tmp/project/scripts/export.sh"
workflow_calls="$tmp/workflow-calls"
mkdir -p "$tmp/workflow-bin"
cat > "$tmp/workflow-bin/dnf" <<'EOF'
#!/usr/bin/env bash
echo "unexpected direct dnf invocation" >&2
exit 1
EOF
cat > "$tmp/workflow-bin/sudo" <<'EOF'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >> "$WORKFLOW_CALLS"
if [ -n "${SUDO_ASKPASS+x}" ] || [ -n "${SUDO_ASKPASS_REQUIRE+x}" ]; then exit 2; fi
if [[ " $* " == *" check-update "* ]]; then exit "${UPDATE_CHECK_TEST_EXIT:-100}"; fi
exit "${UPDATE_TEST_EXIT:-0}"
EOF
cat > "$tmp/workflow-bin/chezmoi" <<'EOF'
#!/usr/bin/env bash
printf 'dot_example\0'
EOF
chmod +x "$tmp/workflow-bin/dnf" "$tmp/workflow-bin/sudo" "$tmp/workflow-bin/chezmoi"
export PATH="$tmp/workflow-bin:$PATH"
git -C "$tmp/seed" pull -q "$tmp/private.git" main
printf 'restore from remote\n' > "$tmp/seed/state/restore-test"
git -C "$tmp/seed" add state/restore-test
git -C "$tmp/seed" commit -qm 'remote restore data'
git -C "$tmp/seed" push -q "$tmp/private.git" main
restore_head="$(git --git-dir="$tmp/private.git" rev-parse main)"
: > "$workflow_calls"
PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" \
  make --no-print-directory -C "$tmp/project" restore </dev/null
[ "$(git -C "$backup" rev-parse HEAD)" = "$restore_head" ]
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$restore_head" ]
[ -f "$backup/state/restore-test" ]
[ "$(cat "$workflow_calls")" = $'sudo -n dnf check-update --refresh\nsudo -n dnf upgrade --refresh -y\napply --ignore-role' ]

: > "$workflow_calls"
output="$(PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" \
  make --no-print-directory -C "$tmp/project" restore DRY_RUN=1 </dev/null)"
[[ "$output" == *"DRY-RUN: sudo dnf upgrade --refresh -y"* ]]
[[ "$output" == *"DRY-RUN: sudo dnf check-update --refresh"* ]]
[ "$(cat "$workflow_calls")" = 'apply --ignore-role' ]

: > "$workflow_calls"
output="$(PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" UPDATE_CHECK_TEST_EXIT=0 SUDO_ASKPASS=/fake/askpass SUDO_ASKPASS_REQUIRE=force \
  make --no-print-directory -C "$tmp/project" restore </dev/null)"
[[ "$output" == *"No DNF updates available"* ]]
[ "$(cat "$workflow_calls")" = $'sudo -n dnf check-update --refresh\napply --ignore-role' ]

: > "$workflow_calls"
if output="$(PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" UPDATE_CHECK_TEST_EXIT=1 \
    make --no-print-directory -C "$tmp/project" restore </dev/null 2>&1)"; then
  echo "restore continued after a failed DNF update check" >&2; exit 1
fi
[[ "$output" == *"DNF update check failed; backup was not restored"* ]]
[ "$(cat "$workflow_calls")" = 'sudo -n dnf check-update --refresh' ]

: > "$workflow_calls"
if output="$(PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" UPDATE_TEST_EXIT=1 \
    make --no-print-directory -C "$tmp/project" restore </dev/null 2>&1)"; then
  echo "restore continued after a failed DNF update" >&2; exit 1
fi
[[ "$output" == *"DNF update failed; backup was not restored"* ]]
[ "$(cat "$workflow_calls")" = $'sudo -n dnf check-update --refresh\nsudo -n dnf upgrade --refresh -y' ]

if command -v script >/dev/null 2>&1; then
  : > "$workflow_calls"
  printf -v restore_command 'make --no-print-directory -C %q restore' "$tmp/project"
  printf 'n\n' | PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" \
    script -q -e -c "$restore_command" /dev/null > "$tmp/restore-output" 2>&1
  grep -q 'DNF update declined; continuing restore' "$tmp/restore-output"
  [ "$(cat "$workflow_calls")" = $'sudo dnf check-update --refresh\napply --ignore-role' ]
  : > "$workflow_calls"
  printf 'y\n' | PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" SUDO_ASKPASS=/fake/askpass SUDO_ASKPASS_REQUIRE=force \
    script -q -e -c "$restore_command" /dev/null > "$tmp/restore-output" 2>&1
  [ "$(cat "$workflow_calls")" = $'sudo dnf check-update --refresh\nsudo dnf upgrade --refresh -y\napply --ignore-role' ]
fi

machine_file="$(find "$backup/config/machines" -maxdepth 1 -name '*.yaml' -print -quit)"
sed -i 's/^  dnf: true$/  dnf: false/' "$machine_file"
git -C "$backup" add "$machine_file"
git -C "$backup" commit -qm 'disable DNF for restore test'
git -C "$backup" push -q "$tmp/private.git" main
: > "$workflow_calls"
output="$(PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" \
  make --no-print-directory -C "$tmp/project" restore </dev/null)"
[[ "$output" == *"DNF section disabled, skipping system updates before restore"* ]]
[ "$(cat "$workflow_calls")" = 'apply --ignore-role' ]
restore_head="$(git --git-dir="$tmp/private.git" rev-parse main)"
: > "$workflow_calls"
output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup-state)"
[[ "$output" == *"registered_machines: 1"* && "$output" == *"chezmoi_targets: 1"* ]]
[ ! -s "$workflow_calls" ]
if [ -e "$backup/state.yml" ]; then
  echo "backup-state preview wrote a report" >&2; exit 1
fi

: > "$workflow_calls"
WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup DRY_RUN=1
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$restore_head" ]
[ ! -e "$backup/state/from-current-pc" ]
[ "$(cat "$workflow_calls")" = 'export --ignore-role' ]

: > "$workflow_calls"
WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup
[ "$(cat "$workflow_calls")" = 'export --ignore-role' ]
git --git-dir="$tmp/private.git" cat-file -e main:state/from-current-pc
git --git-dir="$tmp/private.git" cat-file -e main:state.yml
git --git-dir="$tmp/private.git" show main:state.yml > "$tmp/report"
grep -qx 'registered_machines: 1' "$tmp/report"
grep -qx 'chezmoi_targets: 1' "$tmp/report"
grep -qx 'private_files: 0' "$tmp/report"
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" != "$restore_head" ]

mkdir -p "$tmp/workflow-home/Documents"
printf 'private example\n' > "$tmp/workflow-home/Documents/note.txt"
printf 'files:\n  - ~/Documents/note.txt\n' > "$tmp/project/config/private.yaml"
HOME="$tmp/workflow-home" WORKFLOW_CALLS="$workflow_calls" \
  make --no-print-directory -C "$tmp/project" backup
private_file="$backup/.git/rocky-sync-private/Documents/note.txt"
[ -f "$private_file" ]
git --git-dir="$tmp/private.git" show main:state.yml > "$tmp/report"
grep -qx 'private_files: 1' "$tmp/report"
grep -qx 'private_size_bytes: 16' "$tmp/report"
if grep -q 'Documents/note.txt' "$tmp/report"; then
  echo "private filename leaked into report" >&2; exit 1
fi
if git --git-dir="$tmp/private.git" cat-file -e main:Documents/note.txt 2>/dev/null; then
  echo "private file was committed" >&2; exit 1
fi
rm -- "$tmp/workflow-home/Documents/note.txt"
HOME="$tmp/workflow-home" PATH="$tmp/workflow-bin:$PATH" WORKFLOW_CALLS="$workflow_calls" \
  make --no-print-directory -C "$tmp/project" restore </dev/null
[ "$(cat "$tmp/workflow-home/Documents/note.txt")" = 'private example' ]
printf 'files: []\n' > "$tmp/project/config/private.yaml"

cp "$backup/state.yml" "$tmp/previous-report"
remote_before="$(git --git-dir="$tmp/private.git" rev-parse main)"
printf '#!/bin/sh\nexit 1\n' > "$tmp/workflow-bin/chezmoi"
if output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup 2>&1)"; then
  echo "backup accepted a failed report" >&2; exit 1
fi
[[ "$output" == *"backup state:"* ]]
cmp -s "$backup/state.yml" "$tmp/previous-report"
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$remote_before" ]
cat > "$tmp/workflow-bin/chezmoi" <<'EOF'
#!/usr/bin/env bash
printf 'dot_example\0'
EOF

printf 'manual edit\n' > "$backup/state.yml"
: > "$workflow_calls"
if output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup 2>&1)"; then
  echo "backup accepted a manually changed state report" >&2; exit 1
fi
[[ "$output" == *"backup data has uncommitted changes"* ]]
[ ! -s "$workflow_calls" ]
git -C "$backup" restore -- state.yml

printf 'local change\n' > "$backup/state/pending"
: > "$workflow_calls"
if output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup 2>&1)"; then
  echo "backup accepted existing uncommitted data" >&2; exit 1
fi
[[ "$output" == *"backup data has uncommitted changes"* ]]
[[ "$output" == *"git -C $backup status --short"* && "$output" == *"git-sync.sh push --include-report"* ]]
[ ! -s "$workflow_calls" ] && [ -f "$backup/state/pending" ]
rm -- "$backup/state/pending"
git -C "$backup" add unrelated
if output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup 2>&1)"; then
  echo "backup accepted staged changes" >&2; exit 1
fi
[[ "$output" == *"backup checkout has staged changes"* ]]
[[ "$output" == *"git -C $backup restore --staged -- :/"* ]]
git -C "$backup" restore --staged unrelated

git -C "$backup" commit -q --allow-empty -m 'existing local commit'
local_only_head="$(git -C "$backup" rev-parse HEAD)"
remote_before="$(git --git-dir="$tmp/private.git" rev-parse main)"
: > "$workflow_calls"
if output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup 2>&1)"; then
  echo "backup accepted unpublished commits" >&2; exit 1
fi
[[ "$output" == *"backup checkout has unpublished commits"* ]]
[[ "$output" == *"git -C $backup log --oneline FETCH_HEAD..HEAD"* && "$output" == *"git-sync.sh push --include-report"* ]]
[ ! -s "$workflow_calls" ]
[ "$(git -C "$backup" rev-parse HEAD)" = "$local_only_head" ]
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$remote_before" ]
git -C "$backup" push -q "$tmp/private.git" main

remote_before="$(git --git-dir="$tmp/private.git" rev-parse main)"
if WORKFLOW_CALLS="$workflow_calls" EXPORT_TEST_VALUE=partial EXPORT_TEST_EXIT=1 \
    make --no-print-directory -C "$tmp/project" backup >/dev/null 2>&1; then
  echo "backup accepted a failed export" >&2; exit 1
fi
if output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup 2>&1)"; then
  echo "backup accepted changes left by a failed export" >&2; exit 1
fi
[[ "$output" == *"backup data has uncommitted changes"* && "$output" == *"git-sync.sh push --include-report"* ]]
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$remote_before" ]
"$tmp/project/scripts/git-sync.sh" push --include-report
WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup
git --git-dir="$tmp/private.git" merge-base --is-ancestor "$remote_before" main

remote_before="$(git --git-dir="$tmp/private.git" rev-parse main)"
printf '#!/bin/sh\nexit 1\n' > "$tmp/private.git/hooks/pre-receive"
chmod +x "$tmp/private.git/hooks/pre-receive"
if WORKFLOW_CALLS="$workflow_calls" EXPORT_TEST_VALUE=push-failure \
    make --no-print-directory -C "$tmp/project" backup >/dev/null 2>&1; then
  echo "backup accepted a rejected push" >&2; exit 1
fi
failed_push_head="$(git -C "$backup" rev-parse HEAD)"
[ "$failed_push_head" != "$remote_before" ]
rm -- "$tmp/private.git/hooks/pre-receive"
if output="$(WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup 2>&1)"; then
  echo "backup accepted a commit left by a failed push" >&2; exit 1
fi
[[ "$output" == *"backup checkout has unpublished commits"* && "$output" == *"git-sync.sh push --include-report"* ]]
"$tmp/project/scripts/git-sync.sh" push --include-report
[ "$(git --git-dir="$tmp/private.git" rev-parse main)" = "$failed_push_head" ]
WORKFLOW_CALLS="$workflow_calls" make --no-print-directory -C "$tmp/project" backup
git --git-dir="$tmp/private.git" merge-base --is-ancestor "$remote_before" main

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

git init -q --bare -b main "$tmp/empty.git"
empty_config="$tmp/empty-git-config"
empty_url='https://empty-token@backup.invalid/empty.git'
git config --file "$empty_config" remote.origin.url "$empty_url"
git config --file "$empty_config" remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
git config --file "$empty_config" "url.$tmp/empty.git.insteadOf" "$empty_url"
empty_backup="$tmp/empty-backup"
printf 'GIT_BRANCH=main\nREPO_DIR=%s\n' "$empty_backup" > "$tmp/project/.env"
if output="$(env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL -u EMAIL \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$empty_config" 2>&1)"; then
  echo "empty remote accepted without Git identity" >&2; exit 1
fi
[[ "$output" == *"Git commit identity is missing"* && "$output" != *"empty-token"* ]]
[ ! -e "$empty_backup" ]
if git --git-dir="$tmp/empty.git" show-ref --verify --quiet refs/heads/main; then
  echo "branch created without Git identity" >&2; exit 1
fi

git config --file "$empty_config" user.name test
git config --file "$empty_config" user.email test@example.invalid
git config --file "$empty_config" remote.origin.pushurl "$url"
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$empty_config" 2>&1)"; then
  echo "different push target was accepted for initialization" >&2; exit 1
fi
[[ "$output" == *"push and fetch URLs differ"* ]]
[ ! -e "$empty_backup" ]
git config --file "$empty_config" --unset remote.origin.pushurl

printf '#!/bin/sh\nexit 1\n' > "$tmp/empty.git/hooks/pre-receive"
chmod +x "$tmp/empty.git/hooks/pre-receive"
if output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$empty_config" 2>&1)"; then
  echo "rejected initialization push was accepted" >&2; exit 1
fi
[[ "$output" == *"could not initialize the empty remote"* && "$output" != *"empty-token"* ]]
[ ! -e "$empty_backup" ]
if git --git-dir="$tmp/empty.git" show-ref --verify --quiet refs/heads/main; then
  echo "branch created after rejected push" >&2; exit 1
fi
rm -- "$tmp/empty.git/hooks/pre-receive"

output="$(make --no-print-directory -C "$tmp/project" backup-init BACKUP_GIT_CONFIG="$empty_config" 2>&1)"
[[ "$output" == *"Created the initial backup commit"* && "$output" != *"empty-token"* ]]
[ "$(git --git-dir="$tmp/empty.git" rev-list --count main)" = 1 ]
[ -z "$(git --git-dir="$tmp/empty.git" ls-tree --name-only main)" ]
[ "$(git -C "$empty_backup" rev-parse HEAD)" = "$(git --git-dir="$tmp/empty.git" rev-parse main)" ]
make --no-print-directory -C "$tmp/project" backup-init >/dev/null
printf 'backup Git integration checks passed\n'
