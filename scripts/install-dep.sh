#!/usr/bin/env bash
# Install everything rocky-sync needs. Idempotent: only installs what is
# missing, reports installed vs already present. DRY_RUN=1 prints commands.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env

# --- verify Rocky / RHEL 10 ---------------------------------------------
os_id=""; os_version=""
if [ -r /etc/os-release ]; then
  os_id="$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"')"
  os_version="$(sed -n 's/^VERSION_ID=//p' /etc/os-release | tr -d '"')"
fi
case "$os_id" in
  rocky|rhel|almalinux|centos)
    case "$os_version" in
      10*) log "detected $os_id $os_version" ;;
      *) warn "detected $os_id $os_version — this project targets Rocky/RHEL 10.x" ;;
    esac ;;
  *)
    warn "this does not look like Rocky/RHEL (ID=${os_id:-unknown})."
    warn "install-dep uses dnf + EPEL and will likely fail here."
    if ! is_dry_run && ! confirm "Continue anyway?"; then
      die "aborted — run this on your Rocky Linux 10.3 machine"
    fi ;;
esac

# tool -> dnf package providing it
declare -A PKG=(
  [git]=git
  [ansible-playbook]=ansible-core
  [chezmoi]=chezmoi
  [flatpak]=flatpak
  [jq]=jq
  [python3]=python3
  [rsync]=rsync
  [flock]=util-linux
  [sha256sum]=coreutils
)

present=(); missing_pkgs=()
for tool in "${!PKG[@]}"; do
  if have "$tool"; then present+=("$tool"); else missing_pkgs+=("${PKG[$tool]}"); fi
done
log "already present: ${present[*]:-none}"

if [ "${#missing_pkgs[@]}" -eq 0 ]; then
  log "all dependencies already installed, nothing to do"
  exit 0
fi
log "to install: ${missing_pkgs[*]}"

# EPEL + CRB first (chezmoi/ansible-core live there on EL10).
# NOTE: exact EPEL 10.3 package versions were not verified on a live
# Rocky 10.3 machine — if a package is not found, check `dnf search`.
run sudo dnf install -y epel-release
run sudo dnf config-manager --set-enabled crb
run sudo dnf install -y "${missing_pkgs[@]}"

if ! is_dry_run; then
  for tool in "${!PKG[@]}"; do
    have "$tool" || warn "still missing after install: $tool (package ${PKG[$tool]})"
  done
fi
log "install-dep complete"
