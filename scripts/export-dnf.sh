#!/usr/bin/env bash
# Export manually-installed DNF packages + repo state as plain lists.
# Rocky 10 ships DNF4 as the default `dnf` — no dnf5-only commands here.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

if ! section_enabled dnf; then log "dnf section disabled for this PC, skipping"; exit 0; fi
if ! have dnf; then warn "dnf not found, skipping DNF export"; exit 0; fi

out="$(ensure_state_dir dnf)"
tmp_excl="$(mktemp)"; trap 'rm -f "$tmp_excl"' EXIT
cfg_list dnf.exclude_packages > "$tmp_excl"

log "exporting manually-installed DNF packages"
dnf repoquery --userinstalled --qf '%{name}\n' 2>/dev/null | sort -u \
  | filter_excludes "$tmp_excl" | write_file "$out/packages.txt"

# Groups are recorded separately; replaying a group is a deliberate choice.
if dnf group list --installed >/dev/null 2>&1; then
  dnf group list --installed 2>/dev/null | sed -n 's/^ *//p' | grep -v '^$' \
    | write_file "$out/groups.txt" || true
fi

# Repo state: which repos are enabled, so apply can enable repos BEFORE
# trying to install packages from them.
dnf repolist --enabled 2>/dev/null | awk 'NR>1 {print $1}' | sort -u \
  | write_file "$out/repos-enabled.txt" || true

if dnf copr list --enabled >/dev/null 2>&1; then
  dnf copr list --enabled 2>/dev/null | sort -u | write_file "$out/copr-enabled.txt" || true
fi

# Third-party .repo files are added on apply only when the target is missing.
# GPG keys should come from release packages, not copied key files.
# rocky.repo / Rocky-*.repo are never copied or overwritten.
if [ -d /etc/yum.repos.d ]; then
  for repo in /etc/yum.repos.d/*.repo; do
    [ -e "$repo" ] || continue
    case "$(basename "$repo")" in
      rocky.repo|Rocky-*.repo|epel*.repo) continue ;;
    esac
    # shellcheck disable=SC2094 # write_file reads stdin to a temp file first; dest is in repo state
    write_file "$out/repos.d/$(basename "$repo")" < "$repo"
  done
fi

# Packages not from any enabled repo (e.g. installed from a local .rpm)
# cannot be replayed by name — record them as a manifest to handle by hand.
dnf list --extras 2>/dev/null | awk 'NR>1 {print $1}' | sort -u \
  | write_file "$out/local-rpms-manifest.txt" || true

log "DNF export done -> $out"
