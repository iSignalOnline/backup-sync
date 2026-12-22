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
  --common "$PROJECT_DIR/config/common.yaml" \
  --machine "$PROJECT_DIR/config/machines/example.yaml" get sync.snap)"
if [ "$snap" = "false" ]; then note "ok  sync.snap=false by default"; else note "FAIL sync.snap=$snap"; fail=1; fi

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
if [[ "$auth_help" == *"GIT_SSH_KEY is an optional path"* &&
      "$auth_help" == *"personal access token as the password"* ]]; then
  note "ok  Git authentication guidance"
else
  note "FAIL Git authentication guidance"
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
