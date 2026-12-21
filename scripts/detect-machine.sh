#!/usr/bin/env bash
# Print this PC's identity: machine-id hash + config file. The raw
# machine-id is never printed or committed.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

hash="$(machine_hash)"
cfg="$(machine_config_file)"
printf 'machine-id hash: %s\n' "$hash"
printf 'config file:     %s\n' "$cfg"
if [ -f "$cfg" ]; then
  printf 'machine name:    %s\n' "$(cfg_get machine_name)"
  printf 'role:            %s\n' "$(cfg_get role)"
else
  printf 'config:          MISSING — run: make register-machine\n'
fi
