#!/usr/bin/env bash
# Export other ecosystems as lists, only if the tool is present.
# Snap included but gated: off by default (see config/common.yaml for why).
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

out="$(ensure_state_dir extras)"

if have pipx; then pipx list --short 2>/dev/null | write_file "$out/pipx.txt" || true; fi
if have uv;   then uv tool list 2>/dev/null     | write_file "$out/uv-tools.txt" || true; fi
if have npm;  then npm ls -g --depth=0 2>/dev/null | write_file "$out/npm-global.txt" || true; fi
if have pnpm; then pnpm ls -g --depth=0 2>/dev/null | write_file "$out/pnpm-global.txt" || true; fi
if have cargo; then cargo install --list 2>/dev/null | write_file "$out/cargo.txt" || true; fi

if section_enabled snap; then
  if have snap; then
    # name, version, rev, tracking(channel), publisher, notes(classic etc.)
    snap list 2>/dev/null | write_file "$out/snap.txt" || true
  else
    warn "snap section enabled but snap not found, skipping"
  fi
else
  log "snap section disabled (default), skipping"
fi

log "extras export done -> $out"
