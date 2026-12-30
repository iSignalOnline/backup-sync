#!/usr/bin/env bash
# Checks: bash -n on every script, shellcheck if available, every Makefile
# target documented, config parser sanity, dry-run smoke tests.
# Installs nothing, touches no systemd, pushes no git.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fail=0
note() { printf '  %s\n' "$*"; }

log "bash -n on every script"
for f in "$PROJECT_DIR"/scripts/*.sh; do
  if bash -n "$f"; then note "ok  $(basename "$f")"; else note "FAIL $(basename "$f")"; fail=1; fi
done
if have python3; then
  python3 -m py_compile "$PROJECT_DIR/scripts/config.py" && note "ok  config.py compiles"
fi

log "shellcheck"
if have shellcheck; then
  if shellcheck "$PROJECT_DIR"/scripts/*.sh; then note "ok  shellcheck clean"; else fail=1; fi
else
  note "shellcheck not installed, skipping (dnf install ShellCheck on Rocky)"
fi

log "every Makefile target has a ## description"
while IFS= read -r line; do
  case "$line" in
    [a-z]*:*)
      case "$line" in
        *'## '*) note "ok  ${line%%:*}" ;;
        *) note "FAIL undocumented target: ${line%%:*}"; fail=1 ;;
      esac ;;
  esac
done < "$PROJECT_DIR/Makefile"

log "config parser (example + common)"
role="$(python3 "$PROJECT_DIR/scripts/config.py" \
  --common "$PROJECT_DIR/config/common.yaml" \
  --machine "$PROJECT_DIR/config/machines/example.yaml" get role)"
if [ "$role" = "both" ]; then note "ok  role=$role"; else note "FAIL role=$role"; fail=1; fi
snap="$(python3 "$PROJECT_DIR/scripts/config.py" \
  --common "$PROJECT_DIR/config/common.yaml" get sync.snap)"
if [ "$snap" = "true" ]; then note "ok  common sync.snap=true"; else note "FAIL common sync.snap=$snap"; fail=1; fi
snap="$(python3 "$PROJECT_DIR/scripts/config.py" \
  --common "$PROJECT_DIR/config/common.yaml" \
  --machine "$PROJECT_DIR/config/machines/example.yaml" get sync.snap)"
if [ "$snap" = "true" ]; then note "ok  example sync.snap=true"; else note "FAIL example sync.snap=$snap"; fail=1; fi
snap="$(python3 "$PROJECT_DIR/scripts/config.py" \
  --common "$PROJECT_DIR/config/common.yaml" \
  --machine <(printf 'sync:\n  snap: false\n') get sync.snap)"
if [ "$snap" = "false" ]; then note "ok  machine can disable sync.snap"; else note "FAIL disabled sync.snap=$snap"; fail=1; fi

log "machine identity"
identity_tmp="$(mktemp -d)"
trap 'rm -rf -- "$identity_tmp"' EXIT
id1=0123456789abcdef0123456789abcdef
id2=fedcba9876543210fedcba9876543210
printf '%s\n' "$id1" > "$identity_tmp/primary"
printf '%s\n' "$id2" > "$identity_tmp/fallback"
expected1="$(printf '%s' "$id1" | sha256sum | cut -c1-12)"
expected2="$(printf '%s' "$id2" | sha256sum | cut -c1-12)"
if [ "$(machine_hash "$identity_tmp/primary" "$identity_tmp/fallback")" = "$expected1" ]; then
  note "ok  primary machine ID takes precedence"
else
  note "FAIL primary machine ID"; fail=1
fi
for invalid in '' uninitialized 00000000000000000000000000000000 invalid; do
  printf '%s\n' "$invalid" > "$identity_tmp/primary"
  if [ "$(machine_hash "$identity_tmp/primary" "$identity_tmp/fallback")" != "$expected2" ]; then
    note "FAIL fallback for unusable machine ID"; fail=1
  fi
done
if [ "$(machine_hash "$identity_tmp/missing" "$identity_tmp/fallback")" = "$expected2" ]; then
  note "ok  missing or unusable primary falls back"
else
  note "FAIL missing primary fallback"; fail=1
fi
if identity_error="$(machine_hash "$identity_tmp/missing" "$identity_tmp/primary" 2>&1)"; then
  note "FAIL missing machine ID accepted"; fail=1
elif [[ "$identity_error" == *"uuidgen | tr -d '-'"* && "$identity_error" == *"/etc/machine-id"* ]]; then
  note "ok  missing machine ID reports creation guidance"
else
  note "FAIL missing machine ID guidance"; fail=1
fi
if ( machine_hash() { return 1; }; machine_config_file >/dev/null ); then
  note "FAIL machine config path accepted a missing ID"; fail=1
else
  note "ok  machine config path fails without an ID"
fi

log "local and remote backup reset"
reset_test="$identity_tmp/reset-test"
mkdir -p "$reset_test/project/scripts" "$reset_test/project/.backup-repo/config/machines/nested" \
  "$reset_test/project/.backup-repo/state" "$reset_test/outside" "$reset_test/tmp"
cp "$PROJECT_DIR/Makefile" "$reset_test/project/"
cp "$PROJECT_DIR/scripts/"{backup-reset.sh,lib.sh,git-credential-backup-token.sh} "$reset_test/project/scripts/"
git -C "$reset_test/project/.backup-repo" init -q -b main
git init -q --bare -b main "$reset_test/remote.git"
git -C "$reset_test/project/.backup-repo" config user.name Test
git -C "$reset_test/project/.backup-repo" config user.email test@example.invalid
git -C "$reset_test/project/.backup-repo" config backupSync.useOrigin true
git -C "$reset_test/project/.backup-repo" config remote.origin.url 'https://dummy-token@example.invalid/backup.git'
git -C "$reset_test/project/.backup-repo" config "url.$reset_test/remote.git.insteadOf" 'https://dummy-token@example.invalid/backup.git'
printf 'GIT_BRANCH=main\n' > "$reset_test/project/.env"
printf 'keep\n' > "$reset_test/project/.backup-repo/config/machines/one.yaml"
printf 'keep too\n' > "$reset_test/project/.backup-repo/config/machines/two.yaml"
printf 'remove\n' > "$reset_test/project/.backup-repo/config/machines/nested/other.yaml"
printf 'remove\n' > "$reset_test/project/.backup-repo/state/data"
printf 'remove\n' > "$reset_test/project/.backup-repo/.hidden"
printf 'outside\n' > "$reset_test/outside/keep"
ln -s "$reset_test/outside" "$reset_test/project/.backup-repo/link"
git -C "$reset_test/project/.backup-repo" add .
git -C "$reset_test/project/.backup-repo" commit -qm 'test backup'
reset_head="$(git -C "$reset_test/project/.backup-repo" rev-parse HEAD)"
git -C "$reset_test/project/.backup-repo" push -q "$reset_test/remote.git" main
if TMPDIR="$reset_test/tmp" make --no-print-directory -C "$reset_test/project" backup-reset DRY_RUN=1 \
    > "$reset_test/output" 2>&1 &&
    [ -f "$reset_test/project/.backup-repo/state/data" ] &&
    [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$reset_head" ] &&
    grep -q 'state/data' "$reset_test/output"; then
  note "ok  backup reset preview preserves files and remote history"
else
  note "FAIL backup reset preview"; fail=1
fi
if TMPDIR="$reset_test/tmp" make --no-print-directory -C "$reset_test/project" backup-reset YES=1 \
    </dev/null > "$reset_test/output" 2>&1; then
  note "FAIL unconfirmed backup reset was accepted"; fail=1
elif [ -f "$reset_test/project/.backup-repo/state/data" ] &&
    [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$reset_head" ] &&
    grep -q 'interactive confirmation required' "$reset_test/output"; then
  note "ok  backup reset requires interactive confirmation even with YES=1"
else
  note "FAIL backup reset confirmation"; fail=1
fi
printf 'staged\n' > "$reset_test/project/.backup-repo/state/data"
git -C "$reset_test/project/.backup-repo" add state/data
if TMPDIR="$reset_test/tmp" make --no-print-directory -C "$reset_test/project" backup-reset DRY_RUN=1 \
    > "$reset_test/output" 2>&1; then
  note "FAIL backup reset accepted staged changes"; fail=1
elif grep -q 'has staged changes' "$reset_test/output"; then
  note "ok  backup reset rejects staged changes"
else
  note "FAIL staged backup reset handling"; fail=1
fi
git -C "$reset_test/project/.backup-repo" restore --staged state/data
git -C "$reset_test/project/.backup-repo" config remote.origin.pushurl 'https://dummy-token@example.invalid/other.git'
if TMPDIR="$reset_test/tmp" make --no-print-directory -C "$reset_test/project" backup-reset DRY_RUN=1 \
    > "$reset_test/output" 2>&1; then
  note "FAIL backup reset accepted a different push destination"; fail=1
elif grep -q 'push destination matching the fetch destination' "$reset_test/output"; then
  note "ok  backup reset rejects a different push destination"
else
  note "FAIL backup reset push destination handling"; fail=1
fi
git -C "$reset_test/project/.backup-repo" config --unset remote.origin.pushurl
if have script; then
  printf -v reset_command 'make --no-print-directory -C %q backup-reset' "$reset_test/project"
  if printf 'NO\n' | TMPDIR="$reset_test/tmp" script -q -e -c "$reset_command" /dev/null > "$reset_test/output" 2>&1; then
    note "FAIL cancelled backup reset was accepted"; fail=1
  elif [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$reset_head" ] &&
      [ -f "$reset_test/project/.backup-repo/state/data" ]; then
    note "ok  cancelling backup reset leaves local and remote unchanged"
  else
    note "FAIL cancelled backup reset"; fail=1
  fi
  printf '#!/bin/sh\nexit 1\n' > "$reset_test/remote.git/hooks/pre-receive"
  chmod +x "$reset_test/remote.git/hooks/pre-receive"
  if printf 'RESET\n' | TMPDIR="$reset_test/tmp" script -q -e -c "$reset_command" /dev/null > "$reset_test/output" 2>&1; then
    note "FAIL rejected backup reset push was accepted"; fail=1
  elif grep -q 'remote reset failed' "$reset_test/output" &&
      [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$reset_head" ] &&
      [ "$(git -C "$reset_test/project/.backup-repo" rev-parse HEAD)" = "$reset_head" ] &&
      [ -f "$reset_test/project/.backup-repo/state/data" ]; then
    note "ok  rejected push preserves local files and remote"
  else
    note "FAIL rejected backup reset push"; fail=1
  fi
  rm -- "$reset_test/remote.git/hooks/pre-receive"
  competing_head="$(printf 'concurrent update\n' | git -C "$reset_test/project/.backup-repo" \
    commit-tree "$reset_head^{tree}" -p "$reset_head")"
  git -C "$reset_test/project/.backup-repo" push -q "$reset_test/remote.git" \
    "$competing_head:refs/heads/concurrent"
  cat > "$reset_test/project/.backup-repo/.git/hooks/pre-push" <<EOF
#!/bin/sh
git --git-dir="$reset_test/remote.git" update-ref refs/heads/main "$competing_head" "$reset_head"
EOF
  chmod +x "$reset_test/project/.backup-repo/.git/hooks/pre-push"
  if printf 'RESET\n' | TMPDIR="$reset_test/tmp" script -q -e -c "$reset_command" /dev/null > "$reset_test/output" 2>&1; then
    note "FAIL concurrent remote update was overwritten"; fail=1
  elif grep -q 'remote reset failed' "$reset_test/output" &&
      [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$competing_head" ] &&
      [ "$(git -C "$reset_test/project/.backup-repo" rev-parse HEAD)" = "$reset_head" ] &&
      [ -f "$reset_test/project/.backup-repo/state/data" ]; then
    note "ok  concurrent remote update is not overwritten"
  else
    note "FAIL concurrent remote update handling"
    sed -n '1,30p' "$reset_test/output"
    fail=1
  fi
  rm -- "$reset_test/project/.backup-repo/.git/hooks/pre-push"
  if [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$competing_head" ]; then
    git --git-dir="$reset_test/remote.git" update-ref refs/heads/main "$reset_head" "$competing_head"
  fi
  if printf 'RESET\n' | TMPDIR="$reset_test/tmp" script -q -e -c "$reset_command" /dev/null > "$reset_test/output" 2>&1 &&
      [ -f "$reset_test/project/.backup-repo/config/machines/one.yaml" ] &&
      [ -f "$reset_test/project/.backup-repo/config/machines/two.yaml" ] &&
      [ ! -e "$reset_test/project/.backup-repo/config/machines/nested" ] &&
      [ ! -e "$reset_test/project/.backup-repo/state" ] &&
      [ ! -e "$reset_test/project/.backup-repo/.hidden" ] &&
      [ ! -L "$reset_test/project/.backup-repo/link" ] &&
      [ -f "$reset_test/outside/keep" ]; then
    new_reset_head="$(git -C "$reset_test/project/.backup-repo" rev-parse HEAD)"
    if [ "$new_reset_head" != "$reset_head" ] &&
        [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$new_reset_head" ] &&
        [ "$(git --git-dir="$reset_test/remote.git" rev-list --parents -n 1 main)" = "$new_reset_head" ] &&
        [ "$(git --git-dir="$reset_test/remote.git" ls-tree -r --name-only main)" = $'config/machines/one.yaml\nconfig/machines/two.yaml' ] &&
        [ -z "$(git -C "$reset_test/project/.backup-repo" status --porcelain)" ]; then
      note "ok  backup reset replaces remote history with only machine YAML"
      git --git-dir="$reset_test/remote.git" update-ref refs/heads/main "$competing_head" "$new_reset_head"
      if printf 'RESET\n' | TMPDIR="$reset_test/tmp" script -q -e -c "$reset_command" /dev/null > "$reset_test/output" 2>&1 &&
          [ "$(git --git-dir="$reset_test/remote.git" rev-parse main)" = "$(git -C "$reset_test/project/.backup-repo" rev-parse HEAD)" ] &&
          [ "$(git --git-dir="$reset_test/remote.git" rev-list --count main)" = 1 ]; then
        note "ok  remote history resets even when no local files need deletion"
      else
        note "FAIL reset with no local deletions"; fail=1
      fi
    else
      note "FAIL backup reset commit or remote"; fail=1
    fi
  else
    note "FAIL confirmed backup reset"; fail=1
  fi
else
  note "script not installed, skipping interactive backup reset checks"
fi

log "dry-run smoke tests"
DRY_RUN=1 "$PROJECT_DIR/scripts/install-dep.sh" >/dev/null && note "ok  install-dep DRY_RUN=1"
DRY_RUN=1 "$PROJECT_DIR/scripts/install-systemd.sh" install >/dev/null && note "ok  install-systemd DRY_RUN=1"
DRY_RUN=1 "$PROJECT_DIR/scripts/install-systemd.sh" uninstall >/dev/null && note "ok  uninstall-systemd DRY_RUN=1"
"$PROJECT_DIR/scripts/help.sh" >/dev/null && note "ok  help renders"
auth_help="$(make --no-print-directory -C "$PROJECT_DIR" git-auth)"
if [[ "$auth_help" == *"personal access token"* &&
      "$auth_help" == *"BACKUP_GIT_CONFIG=/path/to/config"* ]]; then
  note "ok  Git authentication guidance"
else
  note "FAIL Git authentication guidance"
  fail=1
fi

log "Ansible privilege handling"
apply_test="$identity_tmp/apply-test"
mkdir -p "$apply_test/project/scripts" "$apply_test/project/config" \
  "$apply_test/backup/config/machines" "$apply_test/bin"
cp "$PROJECT_DIR/scripts/"{apply.sh,lib.sh,config.py,permissions.py} "$apply_test/project/scripts/"
cp "$PROJECT_DIR/config/common.yaml" "$apply_test/project/config/"
printf 'files: []\n' > "$apply_test/project/config/dotfiles.yaml"
git init -q "$apply_test/backup"
cat > "$apply_test/backup/config/machines/$(machine_hash).yaml" <<'EOF'
role: both
sync:
  dotfiles: false
  flatpak: false
  vscode_extensions: false
  gnome_settings: false
EOF
cat > "$apply_test/bin/ansible-playbook" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' CALL "$@" >> "$ANSIBLE_TEST_ARGS"
exit "${ANSIBLE_TEST_EXIT:-0}"
EOF
chmod +x "$apply_test/bin/ansible-playbook"
args_file="$apply_test/args"
if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=1 \
    ANSIBLE_TEST_ARGS="$args_file" "$apply_test/project/scripts/apply.sh" </dev/null >"$apply_test/output" 2>&1 &&
    grep -qx -- '--check' "$args_file" &&
    grep -qx -- 'ansible_become_flags=-n' "$args_file" &&
    ! grep -qx -- '--ask-become-pass' "$args_file"; then
  note "ok  non-interactive Ansible check cannot prompt"
else
  note "FAIL non-interactive Ansible check"; fail=1
fi

: > "$args_file"
if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=0 YES=1 \
    ANSIBLE_TEST_ARGS="$args_file" "$apply_test/project/scripts/apply.sh" </dev/null >"$apply_test/output" 2>&1 &&
    [ "$(grep -cx CALL "$args_file")" = 2 ] &&
    [ "$(grep -cx -- 'ansible_become_flags=-n' "$args_file")" = 2 ] &&
    ! grep -qx -- '--ask-become-pass' "$args_file"; then
  note "ok  non-interactive Ansible apply cannot prompt"
else
  note "FAIL non-interactive Ansible apply"; fail=1
fi

: > "$args_file"
if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=0 \
    ANSIBLE_TEST_ARGS="$args_file" ANSIBLE_TEST_EXIT=1 \
    "$apply_test/project/scripts/apply.sh" </dev/null >"$apply_test/output" 2>&1; then
  note "FAIL failed Ansible check was accepted"; fail=1
elif grep -q 'Ansible check failed' "$apply_test/output" &&
    [ "$(grep -cx CALL "$args_file")" = 1 ]; then
  note "ok  failed Ansible check prevents apply"
else
  note "FAIL failed Ansible check handling"; fail=1
fi

if have script; then
  : > "$args_file"
  printf -v apply_command '%q' "$apply_test/project/scripts/apply.sh"
  if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=1 \
      ANSIBLE_TEST_ARGS="$args_file" script -q -e -c "$apply_command" /dev/null </dev/null >"$apply_test/output" 2>&1 &&
      grep -qx -- '--ask-become-pass' "$args_file" &&
      ! grep -qx -- 'ansible_become_flags=-n' "$args_file"; then
    note "ok  interactive Ansible check requests sudo password"
  else
    note "FAIL interactive Ansible check"; fail=1
  fi
  : > "$args_file"
  if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=0 YES=1 \
      ANSIBLE_TEST_ARGS="$args_file" script -q -e -c "$apply_command" /dev/null </dev/null >"$apply_test/output" 2>&1 &&
      [ "$(grep -cx CALL "$args_file")" = 2 ] &&
      [ "$(grep -cx -- '--ask-become-pass' "$args_file")" = 2 ] &&
      ! grep -qx -- 'ansible_become_flags=-n' "$args_file"; then
    note "ok  interactive Ansible apply requests sudo password"
  else
    note "FAIL interactive Ansible apply"; fail=1
  fi
else
  note "script not installed, skipping interactive Ansible check"
fi

log "missing and existing chezmoi sources"
cp "$PROJECT_DIR/scripts/export-gnome.sh" "$apply_test/project/scripts/"
mkdir -p "$apply_test/home"
cat > "$apply_test/backup/config/machines/$(machine_hash).yaml" <<'EOF'
role: both
sync:
  dotfiles: true
  flatpak: false
  vscode_extensions: false
  gnome_settings: false
EOF
cat > "$apply_test/bin/chezmoi" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$2" >> "$CHEZMOI_TEST_CALLS"
if [ "$2" = "${CHEZMOI_TEST_FAIL:-}" ]; then exit 1; fi
if [ "$2" = state ]; then printf '{"entryState": {}}\n'; fi
EOF
chmod +x "$apply_test/bin/chezmoi"
chezmoi_calls="$apply_test/chezmoi-calls"
for dry_run in 0 1; do
  : > "$chezmoi_calls"
  if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      DRY_RUN="$dry_run" ANSIBLE_TEST_ARGS="$args_file" CHEZMOI_TEST_CALLS="$chezmoi_calls" \
      "$apply_test/project/scripts/apply.sh" </dev/null >"$apply_test/output" 2>&1 &&
      grep -q 'dotfiles source not found; skipping chezmoi' "$apply_test/output" &&
      PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      DRY_RUN="$dry_run" CHEZMOI_TEST_CALLS="$chezmoi_calls" \
      "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1 &&
      grep -q 'dotfiles source not found; skipping chezmoi' "$apply_test/output" &&
      [ ! -s "$chezmoi_calls" ] && [ ! -e "$apply_test/backup/dotfiles" ]; then
    note "ok  missing source skipped during apply and export (DRY_RUN=$dry_run)"
  else
    note "FAIL missing chezmoi source (DRY_RUN=$dry_run)"; fail=1
  fi
done

mkdir "$apply_test/backup/dotfiles"
: > "$chezmoi_calls"
if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
    DRY_RUN=0 ANSIBLE_TEST_ARGS="$args_file" CHEZMOI_TEST_CALLS="$chezmoi_calls" \
    "$apply_test/project/scripts/apply.sh" </dev/null >"$apply_test/output" 2>&1 &&
    PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
    DRY_RUN=0 CHEZMOI_TEST_CALLS="$chezmoi_calls" \
    "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1 &&
    grep -qx managed "$chezmoi_calls" && grep -qx diff "$chezmoi_calls" &&
    grep -qx apply "$chezmoi_calls" && grep -qx re-add "$chezmoi_calls"; then
  note "ok  existing source is applied and exported"
else
  note "FAIL existing chezmoi source"; fail=1
fi
if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
    DRY_RUN=0 ANSIBLE_TEST_ARGS="$args_file" CHEZMOI_TEST_CALLS="$chezmoi_calls" CHEZMOI_TEST_FAIL=diff \
    "$apply_test/project/scripts/apply.sh" </dev/null >"$apply_test/output" 2>&1 ||
    PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
    DRY_RUN=0 CHEZMOI_TEST_CALLS="$chezmoi_calls" CHEZMOI_TEST_FAIL=re-add \
    "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1; then
  note "FAIL chezmoi errors were accepted"; fail=1
else
  note "ok  chezmoi errors stop apply and export"
fi
rmdir "$apply_test/backup/dotfiles"
printf 'not a directory\n' > "$apply_test/backup/dotfiles"
for script_name in apply.sh export-gnome.sh; do
  if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      DRY_RUN=1 ANSIBLE_TEST_ARGS="$args_file" CHEZMOI_TEST_CALLS="$chezmoi_calls" \
      "$apply_test/project/scripts/$script_name" </dev/null >"$apply_test/output" 2>&1; then
    note "FAIL $script_name accepted an invalid chezmoi source"; fail=1
  elif grep -q 'dotfiles source is not a directory' "$apply_test/output"; then
    note "ok  $script_name rejects an invalid chezmoi source"
  else
    note "FAIL $script_name invalid source error"; fail=1
  fi
done

log "global chezmoi file list"
if have chezmoi; then
  rm -- "$apply_test/bin/chezmoi" "$apply_test/backup/dotfiles"
  mkdir -p "$apply_test/home/.config"
  printf 'local setting\n' > "$apply_test/home/.config/mimeapps.list"
  cat > "$apply_test/project/config/dotfiles.yaml" <<'EOF'
files:
  - ~/.config/mimeapps.list
  - ~/.config/missing.list
EOF
  if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      XDG_CONFIG_HOME="$apply_test/home/.config" XDG_CACHE_HOME="$apply_test/home/.cache" \
      XDG_STATE_HOME="$apply_test/home/.local/state" DRY_RUN=1 \
      "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1 &&
      [ ! -e "$apply_test/backup/dotfiles" ] &&
      grep -q 'DRY-RUN: chezmoi .* add ' "$apply_test/output" &&
      grep -q 'configured dotfile does not exist' "$apply_test/output"; then
    note "ok  configured files are previewed without creating the source"
  else
    note "FAIL global dotfile dry-run"; fail=1
  fi
  if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      XDG_CONFIG_HOME="$apply_test/home/.config" XDG_CACHE_HOME="$apply_test/home/.cache" \
      XDG_STATE_HOME="$apply_test/home/.local/state" DRY_RUN=0 \
      "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1 &&
      [ -f "$apply_test/backup/dotfiles/dot_config/mimeapps.list" ] &&
      [ -f "$apply_test/backup/state/dotfiles-permissions.json" ] &&
      grep -q 'configured dotfile does not exist' "$apply_test/output"; then
    note "ok  configured file is added and missing file is skipped"
  else
    note "FAIL global dotfile export"; fail=1
  fi
  printf 'files: []\n' > "$apply_test/project/config/dotfiles.yaml"
  if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      XDG_CONFIG_HOME="$apply_test/home/.config" XDG_CACHE_HOME="$apply_test/home/.cache" \
      XDG_STATE_HOME="$apply_test/home/.local/state" DRY_RUN=0 \
      "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1 &&
      [ -f "$apply_test/backup/dotfiles/dot_config/mimeapps.list" ]; then
    note "ok  removing a list entry leaves the file tracked"
  else
    note "FAIL additive dotfile list"; fail=1
  fi
  printf '.config/mimeapps.list\n' > "$apply_test/backup/dotfiles/.chezmoiignore"
  printf 'files:\n  - ~/.config/mimeapps.list\n' > "$apply_test/project/config/dotfiles.yaml"
  if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      XDG_CONFIG_HOME="$apply_test/home/.config" XDG_CACHE_HOME="$apply_test/home/.cache" \
      XDG_STATE_HOME="$apply_test/home/.local/state" DRY_RUN=0 \
      "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1; then
    note "FAIL ignored configured dotfile accepted"; fail=1
  elif grep -q 'configured dotfile was not added to chezmoi' "$apply_test/output"; then
    note "ok  ignored configured dotfile reports an error"
  else
    note "FAIL ignored configured dotfile error"; fail=1
  fi
  rm -- "$apply_test/backup/dotfiles/.chezmoiignore"
  for unsafe in '~/.config' '~/.ssh/id_rsa' '../outside'; do
    printf 'files:\n  - %s\n' "$unsafe" > "$apply_test/project/config/dotfiles.yaml"
    if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
        XDG_CONFIG_HOME="$apply_test/home/.config" XDG_CACHE_HOME="$apply_test/home/.cache" \
        XDG_STATE_HOME="$apply_test/home/.local/state" DRY_RUN=0 \
        "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1; then
      note "FAIL unsafe configured dotfile accepted: $unsafe"; fail=1
    else
      note "ok  unsafe configured dotfile rejected: $unsafe"
    fi
  done
  ln -s "$apply_test/home/.config/mimeapps.list" "$apply_test/home/.config/link"
  printf 'files:\n  - ~/.config/link\n' > "$apply_test/project/config/dotfiles.yaml"
  if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
      XDG_CONFIG_HOME="$apply_test/home/.config" XDG_CACHE_HOME="$apply_test/home/.cache" \
      XDG_STATE_HOME="$apply_test/home/.local/state" DRY_RUN=0 \
      "$apply_test/project/scripts/export-gnome.sh" </dev/null >"$apply_test/output" 2>&1; then
    note "FAIL symlink configured dotfile accepted"; fail=1
  else
    note "ok  symlink configured dotfile rejected"
  fi
else
  note "chezmoi not installed, skipping global dotfile integration checks"
fi

log "explicit backup and restore role overrides"
cat > "$apply_test/backup/config/machines/$(machine_hash).yaml" <<'EOF'
role: source
sync:
  dotfiles: false
  flatpak: false
  vscode_extensions: false
  gnome_settings: false
  browsers: false
EOF
: > "$args_file"
if PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
    DRY_RUN=1 ANSIBLE_TEST_ARGS="$args_file" "$apply_test/project/scripts/apply.sh" \
    </dev/null >"$apply_test/output" 2>&1 && [ ! -s "$args_file" ] &&
    PATH="$apply_test/bin:$PATH" HOME="$apply_test/home" REPO_DIR="$apply_test/backup" \
    DRY_RUN=1 ANSIBLE_TEST_ARGS="$args_file" "$apply_test/project/scripts/apply.sh" --ignore-role \
    </dev/null >"$apply_test/output" 2>&1 && grep -qx -- '--check' "$args_file"; then
  note "ok  restore overrides source role while ordinary apply respects it"
else
  note "FAIL restore role override"; fail=1
fi

cat > "$apply_test/backup/config/machines/$(machine_hash).yaml" <<'EOF'
role: target
sync:
  browsers: true
EOF
cp "$PROJECT_DIR/scripts/"{export.sh,export-browsers.sh} "$apply_test/project/scripts/"
for exporter in export-dnf export-flatpak export-vscode export-extras export-system export-gnome; do
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${0##*/}" >> "$EXPORT_TEST_CALLS"\n' \
    > "$apply_test/project/scripts/$exporter.sh"
  chmod +x "$apply_test/project/scripts/$exporter.sh"
done
python_path="$(command -v python3)"
cat > "$apply_test/bin/python3" <<EOF
#!/usr/bin/env bash
if [[ "\$1" = */browsers.py ]]; then
  printf '%s\n' "\$@" > "\$BROWSER_TEST_ARGS"
else
  exec "$python_path" "\$@"
fi
EOF
chmod +x "$apply_test/bin/python3"
export_calls="$apply_test/export-calls"
browser_args="$apply_test/browser-args"
: > "$export_calls"
if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=1 \
    EXPORT_TEST_CALLS="$export_calls" BROWSER_TEST_ARGS="$browser_args" \
    "$apply_test/project/scripts/export.sh" </dev/null >"$apply_test/output" 2>&1 &&
    [ ! -s "$export_calls" ] && [ ! -e "$browser_args" ] &&
    PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=1 \
    EXPORT_TEST_CALLS="$export_calls" BROWSER_TEST_ARGS="$browser_args" \
    "$apply_test/project/scripts/export.sh" --ignore-role </dev/null >"$apply_test/output" 2>&1 &&
    [ "$(wc -l < "$export_calls")" = 6 ] &&
    grep -qx -- '--role' "$browser_args" && grep -qx source "$browser_args"; then
  note "ok  backup overrides target role, including browser export"
else
  note "FAIL backup role override"; fail=1
fi
rm -- "$apply_test/bin/python3"

log "firewalld export privilege handling"
cp "$PROJECT_DIR/scripts/export-system.sh" "$apply_test/project/scripts/"
cat > "$apply_test/backup/config/machines/$(machine_hash).yaml" <<'EOF'
sync:
  system_services: false
  firewalld: true
  selinux: false
  etc_files: false
EOF
cat > "$apply_test/bin/firewall-cmd" <<'EOF'
#!/usr/bin/env bash
printf 'test-zone\n'
EOF
cat > "$apply_test/bin/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$SUDO_TEST_ARGS"
if [ -n "${SUDO_ASKPASS+x}" ] || [ -n "${SUDO_ASKPASS_REQUIRE+x}" ]; then exit 2; fi
if [ "${SUDO_TEST_EXIT:-0}" != 0 ]; then exit "$SUDO_TEST_EXIT"; fi
if [ "${1:-}" = "-n" ]; then shift; fi
exec "$@"
EOF
chmod +x "$apply_test/bin/firewall-cmd" "$apply_test/bin/sudo"
if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=1 \
    SUDO_ASKPASS=/fake/askpass SUDO_ASKPASS_REQUIRE=force \
    SUDO_TEST_ARGS="$args_file" "$apply_test/project/scripts/export-system.sh" </dev/null >"$apply_test/output" 2>&1 &&
    [ "$(head -n 1 "$args_file")" = "-n" ] &&
    grep -qx 'firewall-cmd' "$args_file" &&
    grep -q 'firewalld-permanent.txt' "$apply_test/output"; then
  note "ok  unattended firewalld export uses non-interactive sudo"
else
  note "FAIL unattended firewalld export"; fail=1
fi
if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=1 \
    SUDO_ASKPASS=/fake/askpass SUDO_ASKPASS_REQUIRE=force \
    SUDO_TEST_ARGS="$args_file" SUDO_TEST_EXIT=1 \
    "$apply_test/project/scripts/export-system.sh" </dev/null >"$apply_test/output" 2>&1; then
  note "FAIL firewalld authorization failure was accepted"; fail=1
elif grep -q 'could not export firewalld configuration' "$apply_test/output" &&
    ! grep -q 'firewalld-permanent.txt' "$apply_test/output"; then
  note "ok  failed firewalld authorization stops export"
else
  note "FAIL firewalld authorization failure handling"; fail=1
fi
if have script; then
  printf -v export_command '%q' "$apply_test/project/scripts/export-system.sh"
  if PATH="$apply_test/bin:$PATH" REPO_DIR="$apply_test/backup" DRY_RUN=1 \
      SUDO_TEST_ARGS="$args_file" script -q -e -c "$export_command" /dev/null </dev/null >"$apply_test/output" 2>&1 &&
      [ "$(head -n 1 "$args_file")" = "firewall-cmd" ]; then
    note "ok  interactive firewalld export uses terminal sudo"
  else
    note "FAIL interactive firewalld export"; fail=1
  fi
fi

log "Ansible exported state"
if bash "$PROJECT_DIR/scripts/test-ansible-state.sh"; then
  note "ok  Ansible state-list handling"
else
  fail=1
fi

log "permissions metadata"
if python3 "$PROJECT_DIR/scripts/test-permissions.py"; then
  note "ok  permissions metadata"
else
  fail=1
fi

log "browser backup"
if python3 "$PROJECT_DIR/scripts/test-browsers.py"; then
  note "ok  browser backup"
else
  fail=1
fi

log "private file transfer"
if python3 "$PROJECT_DIR/scripts/test-private-files.py"; then
  note "ok  private file transfer"
else
  fail=1
fi

log "backup state statistics"
if python3 "$PROJECT_DIR/scripts/test-backup-state.py"; then
  note "ok  backup state statistics"
else
  fail=1
fi

log "make zip cleanup"
zip_test="$identity_tmp/zip-test"
zip_dir="$zip_test/sample-dir"
mkdir -p "$zip_dir/sub"
cp "$PROJECT_DIR/Makefile" "$zip_dir/"
printf 'a\n' > "$zip_dir/a.txt"
printf 'b\n' > "$zip_dir/sub/b.txt"
printf 'keep\n' > "$zip_dir/keep.zip"
printf 'keep7\n' > "$zip_dir/keep.7z"
printf 'old1\n' > "$zip_dir/sample-dir-20260101-010101.zip"
printf 'old2\n' > "$zip_dir/sample-dir-20260102-020202.7z"
if make --no-print-directory -C "$zip_dir" zip ZIP_FORMAT=tar > "$zip_test/output" 2>&1; then
  note "FAIL make zip accepted unsupported ZIP_FORMAT"; fail=1
elif grep -q 'unsupported ZIP_FORMAT' "$zip_test/output"; then
  note "ok  make zip rejects unsupported ZIP_FORMAT"
else
  note "FAIL make zip unsupported ZIP_FORMAT error"; fail=1
fi
sevenz_bin=""
for cmd in 7z 7zz 7za; do
  if have "$cmd"; then sevenz_bin="$cmd"; break; fi
done
first_7z=""
if [ -n "$sevenz_bin" ]; then
  if make --no-print-directory -C "$zip_dir" zip > "$zip_test/output" 2>&1; then
    first_7z="$(find "$zip_dir" -maxdepth 1 -type f -name 'sample-dir-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].7z' -print)"
    first_7z_count="$(printf '%s\n' "$first_7z" | sed '/^$/d' | wc -l)"
    if [ ! -e "$zip_dir/sample-dir-20260101-010101.zip" ] &&
        [ ! -e "$zip_dir/sample-dir-20260102-020202.7z" ] &&
        [ -f "$zip_dir/keep.zip" ] &&
        [ -f "$zip_dir/keep.7z" ] &&
        [ "$first_7z_count" = 1 ] &&
        grep -Eq '^Created sample-dir-[0-9]{8}-[0-9]{6}\.7z \([0-9]+\.[0-9]{2} KB\)$' "$zip_test/output" &&
        "$sevenz_bin" l -slt -- "$first_7z" | python3 -c '
import sys
text = sys.stdin.read()
assert "\n----------\n" in text, text
header, body = text.split("\n----------\n", 1)
assert "Type = 7z" in header, header
names = {line[7:].strip() for line in body.splitlines() if line.startswith("Path = ")}
assert "a.txt" in names, names
assert "sub/b.txt" in names, names
assert not any(n.startswith("sample-dir-") and n.endswith((".7z", ".zip")) for n in names), names
'
    then
      note "ok  make zip defaults to 7z, removes old archives, excludes them, and prints KB size"
    else
      note "FAIL make zip default 7z cleanup or archive contents"; fail=1
    fi
  else
    note "FAIL make zip default 7z execution"; fail=1
  fi
  mkdir -p "$zip_test/tiny-dir"
  printf 'x\n' > "$zip_test/tiny-dir/tiny.txt"
  if make --no-print-directory -f "$PROJECT_DIR/Makefile" -C "$zip_test/tiny-dir" zip > "$zip_test/output" 2>&1 &&
      grep -Eq '^Created tiny-dir-[0-9]{8}-[0-9]{6}\.7z \([0-9]+ B\)$' "$zip_test/output"; then
    note "ok  make zip formats byte size for tiny 7z archive"
  else
    note "FAIL make zip byte size formatting"; fail=1
  fi
else
  note "7z not installed, skipping make zip 7z checks"
fi
if have zip; then
  prior_7z="$first_7z"
  if [ -z "$prior_7z" ] || [ ! -e "$prior_7z" ]; then
    prior_7z="$zip_dir/sample-dir-20260103-030303.7z"
    printf 'old7\n' > "$prior_7z"
  fi
  python3 -c 'import os, pathlib, sys; pathlib.Path(sys.argv[1]).write_bytes(os.urandom(1150000))' "$zip_dir/payload.bin"
  if make --no-print-directory -C "$zip_dir" zip ZIP_FORMAT=zip > "$zip_test/output" 2>&1; then
    first_zip="$(find "$zip_dir" -maxdepth 1 -type f -name 'sample-dir-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].zip' -print)"
    first_zip_count="$(printf '%s\n' "$first_zip" | sed '/^$/d' | wc -l)"
    if [ ! -e "$prior_7z" ] &&
        [ -f "$zip_dir/keep.zip" ] &&
        [ -f "$zip_dir/keep.7z" ] &&
        [ "$first_zip_count" = 1 ] &&
        grep -Eq '^Created sample-dir-[0-9]{8}-[0-9]{6}\.zip \([0-9]+\.[0-9]{2} MB\)$' "$zip_test/output" &&
        python3 - "$first_zip" <<'EOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as zf:
    names = set(zf.namelist())
assert "a.txt" in names, names
assert "sub/b.txt" in names, names
assert not any(n.startswith("sample-dir-") and n.endswith((".zip", ".7z")) for n in names), names
EOF
    then
      note "ok  make zip ZIP_FORMAT=zip removes old archives, excludes them, and prints MB size"
      if make --no-print-directory -C "$zip_dir" zip ZIP_FORMAT=zip ZIP_NAME=sample-dir-20991231-235959.zip > "$zip_test/output" 2>&1 &&
          [ ! -e "$first_zip" ] &&
          [ -f "$zip_dir/sample-dir-20991231-235959.zip" ] &&
          [ -f "$zip_dir/keep.zip" ] &&
          [ -f "$zip_dir/keep.7z" ] &&
          python3 - "$zip_dir/sample-dir-20991231-235959.zip" <<'EOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as zf:
    names = set(zf.namelist())
assert not any(n.startswith("sample-dir-") and n.endswith((".zip", ".7z")) for n in names), names
EOF
      then
        note "ok  make zip ZIP_FORMAT=zip with explicit ZIP_NAME replaces prior generated archive"
      else
        note "FAIL make zip ZIP_FORMAT=zip explicit ZIP_NAME"; fail=1
      fi
    else
      note "FAIL make zip ZIP_FORMAT=zip cleanup or archive contents"; fail=1
    fi
  else
    note "FAIL make zip ZIP_FORMAT=zip execution"; fail=1
  fi
else
  note "zip not installed, skipping make zip ZIP_FORMAT=zip checks"
fi

log "backup Git integration"
if bash "$PROJECT_DIR/scripts/test-git-sync.sh"; then
  note "ok  backup Git integration"
else
  fail=1
fi

if [ "$fail" -ne 0 ]; then die "tests FAILED"; fi
log "all tests passed"
