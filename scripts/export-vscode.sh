#!/usr/bin/env bash
# Export VS Code extensions as a list (replayed by installing each one).
# Deliberately NOT VS Code Settings Sync — one method only, no conflicts.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

if ! section_enabled vscode_extensions; then log "vscode section disabled, skipping"; exit 0; fi
if ! have code; then warn "code (VS Code) not found, skipping extension export"; exit 0; fi

out="$(ensure_state_dir vscode)"
code --list-extensions 2>/dev/null | sort -u | write_file "$out/extensions.txt"
log "VS Code extension export done -> $out/extensions.txt"
