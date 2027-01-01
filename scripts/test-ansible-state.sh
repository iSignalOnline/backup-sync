#!/usr/bin/env bash
# Check state-list handling without running privileged or mutating tasks.
set -euo pipefail

project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if ! command -v ansible-playbook >/dev/null 2>&1; then
  echo "ansible-playbook not installed, skipping state-list checks"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
state="$tmp/state"
mkdir -p "$state/dnf" "$state/flatpak" "$state/system/firewalld-zones"
printf '[defaults]\nlocal_tmp = %s/local\nremote_tmp = %s/remote\n' "$tmp" "$tmp" > "$tmp/ansible.cfg"
cat > "$tmp/enabled.json" <<'EOF'
{"sync":{"dnf":true,"flatpak":true,"system_services":true,"selinux":true,"firewalld":true,"etc_files":true},"dnf":{},"flatpak":{"installation":"user"},"etc_allowlist":[]}
EOF
cat > "$tmp/disabled.json" <<'EOF'
{"sync":{"dnf":false,"flatpak":false,"system_services":false,"selinux":false,"firewalld":false,"etc_files":false},"dnf":{},"flatpak":{"installation":"user"},"etc_allowlist":[]}
EOF

run_playbook() {
  ANSIBLE_CONFIG="$tmp/ansible.cfg" ANSIBLE_DISPLAY_SKIPPED_HOSTS=1 \
    ansible-playbook -i localhost, -c local "$project/system/site.yml" --check \
    --start-at-task 'Enable exported COPRs' -e "@$1" -e "state_dir=$state" > "$tmp/output" 2>&1
}

if ! run_playbook "$tmp/enabled.json"; then
  cat "$tmp/output" >&2
  echo "missing state files failed" >&2; exit 1
fi

for path in dnf/copr-enabled.txt dnf/packages.txt flatpak/remotes.txt flatpak/apps.txt \
    system/units-system.txt system/selinux-booleans-local.txt; do
  : > "$state/$path"
done
if ! run_playbook "$tmp/enabled.json"; then
  cat "$tmp/output" >&2
  echo "empty state files failed" >&2; exit 1
fi

printf 'test-owner/test-copr\n' > "$state/dnf/copr-enabled.txt"
printf ' pkg-one \n\npkg-two\n' > "$state/dnf/packages.txt"
printf 'test-remote https://example.invalid\n' > "$state/flatpak/remotes.txt"
printf 'user test-origin org.example.Test stable\n' > "$state/flatpak/apps.txt"
printf 'test-unit.service enabled\n' > "$state/system/units-system.txt"
printf 'test_boolean (on , on)\n' > "$state/system/selinux-booleans-local.txt"
if ! run_playbook "$tmp/disabled.json"; then
  cat "$tmp/output" >&2
  echo "populated state files failed" >&2; exit 1
fi
for item in test-owner/test-copr test-remote org.example.Test test-unit.service test_boolean; do
  grep -Fq "$item" "$tmp/output" || { echo "state item missing: $item" >&2; exit 1; }
done

mkdir -p "$state/dnf/repos.d" "$tmp/repos"
printf 'new repository\n' > "$state/dnf/repos.d/new.repo"
printf 'backup repository\n' > "$state/dnf/repos.d/existing.repo"
printf 'local repository\n' > "$tmp/repos/existing.repo"
printf 'must not copy\n' > "$state/dnf/repos.d/Rocky-test.repo"
printf 'must not copy\n' > "$state/dnf/repos.d/epel-test.repo"
{
  printf '%s\n' '---' '- hosts: localhost' '  gather_facts: false' '  tasks:'
  awk '/^    - name: Add missing third-party repository files$/ {copy=1} /^    - name: Enable exported COPRs$/ {copy=0} copy {print}' "$project/system/site.yml"
} > "$tmp/repos.yml"
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ansible-playbook -i localhost, -c local "$tmp/repos.yml" \
    --check -e "@$tmp/enabled.json" -e "state_dir=$state" -e "dnf_repo_target_dir=$tmp/repos" > "$tmp/output" 2>&1; then
  cat "$tmp/output" >&2; echo "repository preview failed" >&2; exit 1
fi
[ ! -e "$tmp/repos/new.repo" ]
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ansible-playbook -i localhost, -c local "$tmp/repos.yml" \
    -e "@$tmp/enabled.json" -e "state_dir=$state" -e "dnf_repo_target_dir=$tmp/repos" > "$tmp/output" 2>&1; then
  cat "$tmp/output" >&2; echo "repository restore failed" >&2; exit 1
fi
[ "$(cat "$tmp/repos/new.repo")" = 'new repository' ]
[ "$(cat "$tmp/repos/existing.repo")" = 'local repository' ]
[ ! -e "$tmp/repos/Rocky-test.repo" ] && [ ! -e "$tmp/repos/epel-test.repo" ]

printf 'nonexistent-preview-package\n' > "$state/dnf/packages.txt"
cat > "$tmp/dnf-only.json" <<'EOF'
{"sync":{"dnf":true,"flatpak":false,"system_services":false,"selinux":false,"firewalld":false,"etc_files":false},"dnf":{}}
EOF
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ansible-playbook -i localhost, -c local "$project/system/site.yml" \
    --check --start-at-task 'Read exported DNF package list' \
    -e "@$tmp/dnf-only.json" -e "state_dir=$state" > "$tmp/output" 2>&1; then
  cat "$tmp/output" >&2; echo "DNF package preview failed before repository setup" >&2; exit 1
fi
grep -q 'Package availability will be checked during apply' "$tmp/output"
grep -q 'nonexistent-preview-package' "$tmp/output"

mkdir -p "$tmp/library"
cat > "$tmp/library/test_dnf.py" <<'EOF'
#!/usr/bin/python
import os
from ansible.module_utils.basic import AnsibleModule

module = AnsibleModule(argument_spec=dict(name=dict(type='list'), state=dict(type='str')),
                       supports_check_mode=True)
if not os.path.isfile(os.environ['DNF_TEST_REPO']):
    module.fail_json(msg='repository was not restored before package installation')
if 'nonexistent-preview-package' in module.params['name']:
    module.fail_json(msg='package unavailable')
module.exit_json(changed=False)
EOF
{
  printf '%s\n' '---' '- hosts: localhost' '  gather_facts: false' '  tasks:'
  awk '/^    - name: Add missing third-party repository files$/ {copy=1} /^    - name: Enable exported COPRs$/ {copy=0} copy {print}' "$project/system/site.yml"
  awk '/^    - name: Read exported DNF package list$/ {copy=1} /^    - name: Remove ONLY explicitly absent DNF packages$/ {copy=0} copy {sub("ansible.builtin.dnf:", "test_dnf:"); print}' "$project/system/site.yml"
} > "$tmp/repo-packages.yml"
rm -- "$tmp/repos/new.repo"
printf 'available-package\n' > "$state/dnf/packages.txt"
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ANSIBLE_LIBRARY="$tmp/library" \
    ANSIBLE_FILTER_PLUGINS="$project/system/filter_plugins" DNF_TEST_REPO="$tmp/repos/new.repo" \
    ansible-playbook -i localhost, -c local "$tmp/repo-packages.yml" \
    -e "@$tmp/dnf-only.json" -e "state_dir=$state" -e "dnf_packages_file=$state/dnf/packages.txt" \
    -e "dnf_repo_target_dir=$tmp/repos" > "$tmp/output" 2>&1; then
  cat "$tmp/output" >&2; echo "package install did not follow repository restore" >&2; exit 1
fi
printf 'nonexistent-preview-package\n' > "$state/dnf/packages.txt"
if ANSIBLE_CONFIG="$tmp/ansible.cfg" ANSIBLE_LIBRARY="$tmp/library" \
    ANSIBLE_FILTER_PLUGINS="$project/system/filter_plugins" DNF_TEST_REPO="$tmp/repos/new.repo" \
    ansible-playbook -i localhost, -c local "$tmp/repo-packages.yml" \
    -e "@$tmp/dnf-only.json" -e "state_dir=$state" -e "dnf_packages_file=$state/dnf/packages.txt" \
    -e "dnf_repo_target_dir=$tmp/repos" > "$tmp/output" 2>&1; then
  echo "unavailable package did not fail during apply" >&2; exit 1
fi
grep -q 'package unavailable' "$tmp/output"
printf ' pkg-one \n\npkg-two\n' > "$state/dnf/packages.txt"

{
  printf '%s\n' '---' '- hosts: localhost' '  gather_facts: false' '  tasks:'
  awk '/^    - name: Read exported DNF package list$/ {copy=1} /^    - name: Install DNF packages/ {copy=0} copy {print}' "$project/system/site.yml"
  cat <<'EOF'
    - name: Verify the exported package list
      ansible.builtin.assert:
        that:
          - exported_packages == ['pkg-one', 'pkg-two']
EOF
} > "$tmp/packages.yml"
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ANSIBLE_FILTER_PLUGINS="$project/system/filter_plugins" \
    ansible-playbook -i localhost, -c local "$tmp/packages.yml" \
    -e "@$tmp/enabled.json" -e "dnf_packages_file=$state/dnf/packages.txt" > "$tmp/output" 2>&1; then
  cat "$tmp/output" >&2
  echo "populated DNF package list failed" >&2; exit 1
fi

printf '%s\n' \
  'kmod-nvidia-580xx-6.12.0-211.el10_2' 'kmod-nvidia-legacy' \
  'prefix-kmod-nvidia-580xx' 'pkg-exact' 'blocked-a' 'blocked-ab' \
  'class-1' 'class-3' 'literal.name' 'literalXname' \
  > "$state/dnf/packages.txt"
{
  printf '%s\n' '---' '- hosts: localhost' '  gather_facts: false' '  tasks:'
  awk '/^    - name: Read exported DNF package list$/ {copy=1} /^    - name: Install DNF packages/ {copy=0} copy {print}' "$project/system/site.yml"
  cat <<'EOF'
    - name: Verify the filtered package list
      ansible.builtin.assert:
        that:
          - packages_to_install | sort == expected_packages | sort
EOF
} > "$tmp/package-patterns.yml"
cat > "$tmp/machine.yaml" <<'EOF'
sync:
  dnf: true
dnf:
  extra_packages: [extra-ok, kmod-nvidia-extra]
  exclude_packages: [pkg-exact]
  restore_exclude_packages:
    - "kmod-nvidia-*"
    - "blocked-?"
    - "class-[12]"
    - "literal.name"
EOF
python3 "$project/scripts/config.py" --common "$project/config/common.yaml" \
  --machine "$tmp/machine.yaml" dump-json > "$tmp/patterns.json"
cat > "$tmp/patterns-expected.json" <<'EOF'
{"expected_packages":["prefix-kmod-nvidia-580xx","blocked-ab","class-3","literalXname","extra-ok"]}
EOF
cat > "$tmp/no-patterns.json" <<'EOF'
{"sync":{"dnf":true},"dnf":{"extra_packages":["extra-ok"],"exclude_packages":["pkg-exact"]}}
EOF
cat > "$tmp/no-patterns-expected.json" <<'EOF'
{"expected_packages":["kmod-nvidia-580xx-6.12.0-211.el10_2","kmod-nvidia-legacy","prefix-kmod-nvidia-580xx","blocked-a","blocked-ab","class-1","class-3","literal.name","literalXname","extra-ok"]}
EOF
for scenario in patterns no-patterns; do
  if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ANSIBLE_FILTER_PLUGINS="$project/system/filter_plugins" \
      ansible-playbook -i localhost, -c local "$tmp/package-patterns.yml" \
      -e "@$tmp/$scenario.json" -e "@$tmp/$scenario-expected.json" \
      -e "dnf_packages_file=$state/dnf/packages.txt" > "$tmp/output" 2>&1; then
    cat "$tmp/output" >&2
    echo "DNF restore exclusions failed" >&2; exit 1
  fi
done

cat > "$tmp/invalid-patterns.json" <<'EOF'
{"sync":{"dnf":true},"dnf":{"restore_exclude_packages":"kmod-nvidia-*"}}
EOF
if ANSIBLE_CONFIG="$tmp/ansible.cfg" ANSIBLE_FILTER_PLUGINS="$project/system/filter_plugins" \
    ansible-playbook -i localhost, -c local "$tmp/package-patterns.yml" \
    -e "@$tmp/invalid-patterns.json" -e "dnf_packages_file=$state/dnf/packages.txt" > "$tmp/output" 2>&1; then
  echo "invalid DNF restore exclusions were accepted" >&2; exit 1
fi
grep -q 'dnf.restore_exclude_packages must be a list of strings' "$tmp/output" \
  || { cat "$tmp/output" >&2; echo "invalid exclusion error missing" >&2; exit 1; }

cat > "$tmp/all-excluded.json" <<'EOF'
{"sync":{"dnf":true,"flatpak":false,"system_services":false,"selinux":false,"firewalld":false,"etc_files":false},"dnf":{"restore_exclude_packages":["*"]}}
EOF
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ANSIBLE_DISPLAY_SKIPPED_HOSTS=1 \
    ansible-playbook -i localhost, -c local "$project/system/site.yml" --check \
    --start-at-task 'Read exported DNF package list' \
    -e "@$tmp/all-excluded.json" -e "state_dir=$state" > "$tmp/output" 2>&1; then
  cat "$tmp/output" >&2
  echo "all-excluded DNF package list failed" >&2; exit 1
fi
grep -A 1 -F 'TASK [Install DNF packages (exported + extra, minus excluded)]' "$tmp/output" \
  | grep -q 'skipping: \[localhost\]' \
  || { cat "$tmp/output" >&2; echo "all-excluded DNF install was not skipped" >&2; exit 1; }

dest="$tmp/etc/managed.conf"
mkdir -p "$(dirname "$dest")" "$state/system/etc$(dirname "$dest")"
printf 'exported\n' > "$state/system/etc$dest"
printf 'existing\n' > "$dest"
chmod 0600 "$dest"
{
  printf '%s\n' '---' '- hosts: localhost' '  gather_facts: false' '  tasks:'
  awk '/^    - name: Restore allowlisted \/etc files$/ {copy=1} /^  handlers:$/ {copy=0} copy {print}' "$project/system/site.yml"
} > "$tmp/etc-restore.yml"
cat > "$tmp/etc-restore.json" <<EOF
{"sync":{"etc_files":true},"etc_allowlist":["$dest"],"backup_permissions":{"etc":{"$dest":{"mode":"0640","owner":"$(id -u)","group":"$(id -g)"}}}}
EOF
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ansible-playbook -i localhost, -c local "$tmp/etc-restore.yml" \
    --check -e "@$tmp/etc-restore.json" -e "state_dir=$state" > "$tmp/output" 2>&1 ||
    [ "$(stat -c '%a' "$dest")" != 600 ]; then
  cat "$tmp/output" >&2
  echo "/etc permission preview failed or changed the target" >&2; exit 1
fi
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ansible-playbook -i localhost, -c local "$tmp/etc-restore.yml" \
    -e "@$tmp/etc-restore.json" -e "state_dir=$state" > "$tmp/output" 2>&1 ||
    [ "$(stat -c '%a' "$dest")" != 640 ] ||
    [ "$(cat "$dest")" != exported ]; then
  cat "$tmp/output" >&2
  echo "/etc file permissions or contents were not restored" >&2; exit 1
fi

mkdir -p "$tmp/firewalld"
printf 'zone\n' > "$state/system/firewalld-zones/test.xml"
{
  printf '%s\n' '---' '- hosts: localhost' '  gather_facts: false' '  tasks:'
  awk '/^    - name: Restore firewalld zone files$/ {copy=1} /^    # ---------- SELinux/ {copy=0} copy {print}' "$project/system/site.yml" \
    | sed "s@/etc/firewalld/zones/@$tmp/firewalld/@"
  printf '%s\n' '  handlers:' '    - name: Reload firewalld' '      ansible.builtin.debug:' '        msg: reload'
} > "$tmp/zone-restore.yml"
cat > "$tmp/zone-restore.json" <<EOF
{"sync":{"firewalld":true},"backup_permissions":{"zones":{"test.xml":{"mode":"0640","owner":"$(id -u)","group":"$(id -g)"}}}}
EOF
if ! ANSIBLE_CONFIG="$tmp/ansible.cfg" ansible-playbook -i localhost, -c local "$tmp/zone-restore.yml" \
    -e "@$tmp/zone-restore.json" -e "state_dir=$state" > "$tmp/output" 2>&1 ||
    [ "$(stat -c '%a' "$tmp/firewalld/test.xml")" != 640 ] ||
    [ "$(cat "$tmp/firewalld/test.xml")" != zone ]; then
  cat "$tmp/output" >&2
  echo "firewalld zone permissions or contents were not restored" >&2; exit 1
fi

rm -- "$state/dnf/copr-enabled.txt"
mkdir "$state/dnf/copr-enabled.txt"
if run_playbook "$tmp/enabled.json"; then
  echo "unreadable state path was silently accepted" >&2; exit 1
fi
echo "Ansible state-list checks passed"
