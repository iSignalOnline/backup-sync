#!/usr/bin/env bash
# Self-documenting help: parsed from `## description` comments in the
# Makefile, grouped by `##@ Heading` lines. Colour only on a TTY.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if use_color 1; then
  BOLD=$'\033[1m'; CYAN=$'\033[36m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else
  BOLD=""; CYAN=""; DIM=""; RESET=""
fi

printf '%srocky-sync%s — sync two Rocky Linux 10.3 PCs via a private git repo\n' "$BOLD" "$RESET"
printf '%sLists and config text only. Never binaries, never caches.%s\n\n' "$DIM" "$RESET"

awk -v bold="$BOLD" -v cyan="$CYAN" -v reset="$RESET" '
  /^##@ / { printf "%s%s%s\n", bold, substr($0, 5), reset; next }
  /^[a-zA-Z0-9_-]+:.*## / {
    target = $0; sub(/:.*/, "", target)
    desc = $0;   sub(/^[^#]*## /, "", desc)
    printf "  %smake %-18s%s %s\n", cyan, target, reset, desc
  }
' "$PROJECT_DIR/Makefile"

cat <<'EOF'

Variables (pass on the command line):
  DRY_RUN=1   Preview only, change nothing.   e.g. make sync DRY_RUN=1
  YES=1       Skip confirmation prompts.      e.g. make apply YES=1

Examples:
  make help                     # this help (plain `make` does the same)
  make install-dep DRY_RUN=1    # preview dependency installation
  make backup-init              # clone/update the private backup checkout
  make git-auth                 # show Git token setup guidance
  make register-machine         # create this PC's config file
  make backup                   # export and push without applying
  make restore                  # pull and apply without exporting
  make sync DRY_RUN=1           # preview a full sync
  make sync                     # pull, apply, export, commit, push
  make install-systemd          # run `make sync` on a schedule
EOF

printf '\n%sThis PC%s\n' "$BOLD" "$RESET"
load_env
if hash="$(machine_hash 2>/dev/null)"; then
  printf '  machine-id hash : %s\n' "$hash"
  cfg="$(machine_config_file)"
  if [ -f "$cfg" ]; then
    printf '  config file     : %s (found)\n' "$cfg"
  else
    printf '  config file     : %s (MISSING — run: make register-machine)\n' "$cfg"
  fi
else
  printf "  machine-id hash : unavailable (no usable machine ID)\n"
  printf "  machine ID      : create one with: uuidgen | tr -d '-' and place it in /etc/machine-id\n"
fi
if [ "$ENV_FILE_EXISTS" = "1" ]; then
  printf '  .env            : present\n'
  printf '  git repo        : %s\n' "$(backup_uses_origin && backup_origin_valid "$REPO_DIR" && echo configured || echo 'NOT SET')"
  printf '  git branch      : %s\n' "$GIT_BRANCH"
  printf '  repo dir        : %s\n' "$REPO_DIR"
  printf '  sync schedule   : %s\n' "$SYNC_SCHEDULE"
else
  printf '  .env            : MISSING — copy .env.example to .env and fill it in\n'
fi
