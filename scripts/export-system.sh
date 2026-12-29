#!/usr/bin/env bash
# Export system settings: systemd units, firewalld, SELinux local changes,
# sysctl.d, tuned, cron, fonts/themes list, and ONLY etc_allowlist files.
# Never: machine-id, host keys, fstab, hostname, NetworkManager, resolv.conf.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_machine_config >/dev/null

out="$(ensure_state_dir system)"
permissions_paths="$(mktemp)"
permissions_json="$(mktemp)"
firewall_output=""
trap 'rm -f -- "$permissions_paths" "$permissions_json" "$firewall_output"' EXIT

if section_enabled system_services && have systemctl; then
  systemctl list-unit-files --state=enabled,disabled,masked --no-legend 2>/dev/null \
    | awk '{print $1, $2}' | sort | write_file "$out/units-system.txt" || true
  systemctl --user list-unit-files --state=enabled,disabled,masked --no-legend 2>/dev/null \
    | awk '{print $1, $2}' | sort | write_file "$out/units-user.txt" || true
fi

if section_enabled firewalld && have firewall-cmd; then
  firewall_output="$(mktemp)"
  sudo_args=()
  if [ ! -t 0 ]; then sudo_args+=(-n); fi
  if env -u SUDO_ASKPASS -u SUDO_ASKPASS_REQUIRE \
      sudo "${sudo_args[@]}" firewall-cmd --permanent --list-all-zones > "$firewall_output"; then
    write_file "$out/firewalld-permanent.txt" < "$firewall_output"
  else
    die "could not export firewalld configuration; check sudo authorization and firewalld"
  fi
  if [ -d /etc/firewalld/zones ]; then
    for f in /etc/firewalld/zones/*.xml; do
      [ -e "$f" ] || continue
      [ ! -L "$f" ] && [ -f "$f" ] || die "not a regular firewalld zone file: $f"
      # shellcheck disable=SC2094 # write_file reads stdin to a temp file first; dest is in repo state
      write_file "$out/firewalld-zones/$(basename "$f")" < "$f"
      printf '%s\0%s\0' "$(basename "$f")" "$f" >> "$permissions_paths"
    done
  fi
  python3 "$PROJECT_DIR/scripts/permissions.py" capture < "$permissions_paths" > "$permissions_json"
  write_file "$out/firewalld-permissions.json" < "$permissions_json"
fi

if section_enabled selinux && have semanage; then
  # Local customisations only (-C), never the whole policy.
  semanage boolean -l -C 2>/dev/null | write_file "$out/selinux-booleans-local.txt" || true
  semanage fcontext -l -C 2>/dev/null | write_file "$out/selinux-fcontext-local.txt" || true
  semanage port -l -C 2>/dev/null | write_file "$out/selinux-ports-local.txt" || true
fi

# sysctl.d drop-ins (not the distro defaults in /usr/lib)
if [ -d /etc/sysctl.d ]; then
  for f in /etc/sysctl.d/*.conf; do
    [ -e "$f" ] || continue
    # shellcheck disable=SC2094 # write_file reads stdin to a temp file first; dest is in repo state
    write_file "$out/sysctl.d/$(basename "$f")" < "$f"
  done
fi

if have tuned-adm; then
  tuned-adm active 2>/dev/null | write_file "$out/tuned-profile.txt" || true
fi

if have crontab; then
  crontab -l 2>/dev/null | write_file "$out/crontab-user.txt" || true
fi

# Fonts/themes as a list of names (the packages providing them come via DNF).
{
  ls "$HOME/.local/share/fonts" 2>/dev/null || true
  ls "$HOME/.fonts" 2>/dev/null || true
  ls "$HOME/.themes" 2>/dev/null || true
  ls "$HOME/.icons" 2>/dev/null || true
} | sort -u | write_file "$out/fonts-themes.txt"

if section_enabled etc_files; then
  : > "$permissions_paths"
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    [[ "$path" == /etc/* && "$path" != *'/../'* && "$path" != *'/./'* && "$path" != *'//'*
       && "$path" != */.. && "$path" != */. ]] || die "invalid etc_allowlist entry: $path"
    case "$path" in
      /etc/fstab|/etc/hostname|/etc/machine-id|/etc/resolv.conf|/etc/ssh/ssh_host_*|/etc/NetworkManager/*)
        die "refusing to sync per-machine file: $path" ;;
    esac
    [ ! -L "$path" ] && [ -f "$path" ] || die "etc_allowlist entry is not a regular file: $path"
    [ "$(realpath -e -- "$path")" = "$path" ] || die "symlink in etc_allowlist path: $path"
    if [ -r "$path" ]; then
      cat -- "$path" > "$permissions_json"
    else
      sudo_args=(-A)
      if [ ! -t 0 ]; then sudo_args+=(-n); fi
      sudo "${sudo_args[@]}" cat -- "$path" > "$permissions_json" \
        || die "could not read allowlisted file: $path"
    fi
    write_file "$out/etc${path#/etc}" < "$permissions_json"
    printf '%s\0%s\0' "$path" "$path" >> "$permissions_paths"
  done <<EOF
$(cfg_list etc_allowlist)
EOF
  python3 "$PROJECT_DIR/scripts/permissions.py" capture < "$permissions_paths" > "$permissions_json"
  write_file "$out/etc-permissions.json" < "$permissions_json"
fi

log "system export done -> $out"
