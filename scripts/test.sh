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
cp "$PROJECT_DIR/scripts/"{apply.sh,lib.sh,config.py} "$apply_test/project/scripts/"
cp "$PROJECT_DIR/config/common.yaml" "$apply_test/project/config/"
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

log "backup Git integration"
if bash "$PROJECT_DIR/scripts/test-git-sync.sh"; then
  note "ok  backup Git integration"
else
  fail=1
fi

if [ "$fail" -ne 0 ]; then die "tests FAILED"; fi
log "all tests passed"
