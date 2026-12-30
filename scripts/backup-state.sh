#!/usr/bin/env bash
# Print backup checkout statistics.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_backup_checkout
python3 "$PROJECT_DIR/scripts/backup-state.py" --repo "$REPO_DIR"
