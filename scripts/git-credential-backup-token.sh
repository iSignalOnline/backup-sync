#!/usr/bin/env bash
# Git treats a token-only URL as a username; use that value as the password.
set -euo pipefail

[ "${1:-}" = "get" ] || exit 0
token=""
while IFS= read -r line && [ -n "$line" ]; do
  case "$line" in username=*) token="${line#username=}" ;; esac
done
[ -n "$token" ] || exit 0
printf 'username=x-access-token\npassword=%s\n\n' "$token"
