# rocky-sync

**Declarative, plain-text state synchronization for Rocky Linux 10.3 workstations.**

`rocky-sync` synchronizes installed packages, system configuration, and user dotfiles across multiple Rocky Linux 10.3 machines using a dedicated **private Git repository**. The upstream project codebase remains completely separated from your machine state. Only plain-text manifests, declarative configurations, and allowlisted files are tracked—never binaries or caches.

---

## Table of Contents

- [rocky-sync](#rocky-sync)
  - [Table of Contents](#table-of-contents)
  - [Architecture](#architecture)
  - [Quick Start](#quick-start)
    - [Primary Machine (Source)](#primary-machine-source)
    - [Secondary Machine (Target)](#secondary-machine-target)
    - [Updating Project Tasks](#updating-project-tasks)
    - [Migrating from a Combined Checkout](#migrating-from-a-combined-checkout)
  - [Scheduled Synchronization](#scheduled-synchronization)
  - [Make Targets](#make-targets)
  - [Configuration](#configuration)
    - [Environment Variables (`.env`)](#environment-variables-env)
    - [Git Credentials \& Authentication](#git-credentials--authentication)
    - [Per-Machine Configuration](#per-machine-configuration)
  - [Synchronization Scope](#synchronization-scope)
    - [What Is Synced](#what-is-synced)
    - [What Is Never Synced](#what-is-never-synced)
    - [Package Removals](#package-removals)
  - [Managing Dotfiles with chezmoi](#managing-dotfiles-with-chezmoi)
  - [Extending with Custom Ansible Tasks](#extending-with-custom-ansible-tasks)
  - [Safety \& Safeguards](#safety--safeguards)
  - [Troubleshooting](#troubleshooting)
  - [Repository Layout](#repository-layout)

---

## Architecture

No single tool cleanly covers both user-space dotfiles and root-level system state on Enterprise Linux. `rocky-sync` combines the minimal set of proven tools required for full coverage:

| Component | Responsibility |
| :--- | :--- |
| **chezmoi** | User dotfiles, application configs, GNOME `dconf` settings, and age/GPG-encrypted secrets. |
| **Ansible** (local) | Repositories, DNF packages, Flatpak apps, systemd units, `firewalld`, SELinux local policies, and allowlisted `/etc` files. |
| **Bash + Make** | Orchestration, state exporters, safety checks, locking, and CLI interface (`scripts/`). |

> **Compatibility Note:** Rocky Linux 10 ships **DNF4** as the default `dnf` binary (not DNF5). All package queries and operations in this project strictly use DNF4-compatible commands.

---

## Quick Start

Run `make help` (or plain `make`) at any time to view grouped targets, usage examples, and the current machine's configuration status.

### Primary Machine (Source)

Configure a trusted Git credentials file as outlined in [Git Credentials & Authentication](#git-credentials--authentication), then run:

```sh
# 1. Clone the upstream project and enter the directory
git clone <upstream-project-url> rocky-sync && cd rocky-sync

# 2. Create a separate PRIVATE Git repository for your state, then configure .env
cp .env.example .env
# Edit .env to set GIT_BRANCH and an optional custom REPO_DIR

# 3. Preview and install system dependencies (EPEL, CRB, git, ansible-core, chezmoi, flatpak, jq)
make install-dep DRY_RUN=1
make install-dep

# 4. Initialize the private backup repository (supply BACKUP_GIT_CONFIG on first setup only)
make backup-init BACKUP_GIT_CONFIG=/absolute/path/to/backup-git-config

# 5. Register this machine (creates .backup-repo/config/machines/<hash>.yaml)
make register-machine
# Edit the generated YAML to set machine_name, role, sync toggles, and exclusions

# 6. Initialize chezmoi and explicitly add desired dotfiles
chezmoi init --source="$PWD/.backup-repo/dotfiles"
chezmoi add ~/.bashrc

# 7. Preview and execute the initial sync
make sync DRY_RUN=1
make sync

```

> **Note on `REPO_DIR`:** If you set a custom `REPO_DIR` in `.env`, substitute it for `.backup-repo` in the commands above. It must point to a dedicated checkout separate from the project repository (relative paths resolve from the project root).

**How `make backup-init` behaves:**

* On first run, it initializes the private backup checkout independently of the project repository. Subsequent runs update that checkout.
* It does not export or apply machine state; `make sync` handles state transfer.
* If the remote repository is empty, it creates and pushes an initial empty commit to `GIT_BRANCH`. A non-empty remote must already contain `GIT_BRANCH`.
* Missing state lists on a fresh repository are treated as empty until populated by an export.

### Secondary Machine (Target)

Prepare a trusted Git config for the second machine, then run:

```sh
git clone <upstream-project-url> rocky-sync && cd rocky-sync
cp .env.example .env         # Match GIT_BRANCH from the primary machine
make install-dep
make backup-init BACKUP_GIT_CONFIG=/absolute/path/to/backup-git-config
make register-machine        # Generates a unique config for this machine
chezmoi init --source="$PWD/.backup-repo/dotfiles"
make diff                    # Preview Ansible changes without modifying the system
make sync                    # Apply state, export local lists, commit, and push

```

### Updating Project Tasks

To pull upstream improvements to scripts or playbooks without affecting your `.env` or backup state:

```sh
git pull --ff-only
make diff
make sync

```

`make sync` interacts exclusively with the backup checkout's `origin` and stages only `state/`, `dotfiles/`, and `config/machines/`. Always review sensitive data before committing.

### Migrating from a Combined Checkout

If you are migrating from an older setup where project code and backup state shared a single repository:

1. Back up your existing directory.
2. Create a new, dedicated private Git repository and run `make backup-init`.
3. Copy your existing machine configs, `state/`, and managed dotfiles into the corresponding directories inside the new private checkout (exclude example README files from `dotfiles/`).
4. Reinitialize chezmoi to point to the new `dotfiles/` directory.
5. Review all copied files before running `make sync`. Existing combined repositories are not modified or cleaned automatically.

---

## Scheduled Synchronization

Automate periodic synchronization using a systemd user timer:

```sh
make install-systemd         # Install and enable the user timer
make uninstall-systemd       # Disable and remove the user timer

```

* **Schedule:** Controlled by `SYNC_SCHEDULE` in `.env` using standard systemd `OnCalendar` syntax (e.g., `daily` or `*-*-* 09:00`).
* **Behavior:** Configured with `Persistent=true` and a randomized delay.
* **Unattended Execution:** To allow the timer to run while logged out, enable lingering once:
```sh
sudo loginctl enable-linger "$USER"

```



---

## Make Targets

All targets support `DRY_RUN=1` (preview mode) and `YES=1` (skip confirmation prompts). Set `NO_COLOR=1` to disable ANSI color output.

| Target | Description |
| --- | --- |
| `make help` | Display grouped help, machine-id hash, config path, and `.env` status *(default)*. |
| `make sync` | Full workflow: pull → apply → export → commit → push. |
| `make backup` | Pull → export this machine → commit → push; never applies remote state. |
| `make backup-state` | Show aggregate backup checkout statistics without changing files. |
| `make restore` | Pull → optionally update installed DNF packages → apply backup state; never exports or pushes. |
| `make export` | Export current machine state into the backup repo without pushing. |
| `make apply` | Apply repository state locally (runs Ansible `--check --diff` first). |
| `make diff` | Run Ansible in check mode and display diffs without making changes. |
| `make status` | Show machine identity, config, repository, and systemd timer status. |
| `make install-dep` | Idempotently install required system dependencies. |
| `make backup-init` | Initialize a new backup checkout from a Git config or update an existing one. |
| `make backup-reset` | Reset local and remote backup history to only `config/machines/*.yaml`. |
| `make git-auth` | Display Git personal access token setup instructions. |
| `make register-machine` | Generate a per-machine YAML config from the template. |
| `make install-systemd` | Install and enable the systemd user sync timer. |
| `make uninstall-systemd` | Remove the systemd user sync timer. |
| `make test` | Run `bash -n`, `shellcheck` (if installed), help validation, and dry-run checks. |

`make backup` and `make restore` override the machine's `role`, but still honor
the enabled sections and exclusions. Backup state is shared between machines:
backup can replace shared state with this machine's exported values, including
browser settings that have not been restored locally. Dotfiles must already be
added to chezmoi. Restore applies the shared state using the existing additive
restore rules.

Before applying state, `make restore` checks for updates from the machine's
enabled DNF repositories. If updates are available, it asks for confirmation
interactively before running `dnf upgrade --refresh -y`. Declining or having no
updates continues the restore; a failed check or update stops it.
The update is skipped when `sync.dnf` is disabled or DNF is unavailable.
It requires sudo authorization: interactive runs can prompt in the terminal,
while non-interactive runs cannot prompt.
`make apply` and `make sync` do not perform this update. `DRY_RUN=1` previews
the update without running it.

Before `make backup`, commit or otherwise resolve existing changes under
`state/`, `dotfiles/`, `config/machines/`, and `state.yml`, including a newly registered
machine config; it also refuses any staged changes. This prevents unrelated
existing changes from being included in the backup. After pulling, backup also
refuses unpublished commits; review and push those separately before retrying.
Failures can leave exported changes, staged changes, or an unpublished commit.
On the next backup, the error shows commands to review and recover them without
resetting history. The suggested push commits all pending backup data, so review
it first; it may include an incomplete export. Fix the original error and retry
`make backup` afterward. `make backup-reset` is not needed for this recovery.
Neither workflow resets or deletes changes. Both workflows use the same lock as
`make sync`. In dry-run mode the pull is only previewed, so restore previews the
current local checkout and backup cannot check for unpublished commits.

Every `make backup` writes and pushes `state.yml` at the backup checkout root.
It contains a UTC timestamp, registered machine count, chezmoi-managed target
count, file/directory/symlink counts, and regular-file sizes in bytes, MB and
GB (decimal units). It also includes separate aggregate counts and sizes for
the private USB-transfer folder; **these totals are visible in the Git remote**,
though private names and contents are not included. `make backup-state` displays
a fresh report without writing or pushing it.

The figures are a local snapshot taken before the backup commit and push. They
cover the whole checkout, including Git metadata and the private folder, but
exclude `state.yml` itself. Directory counts exclude the respective root;
symlinks are counted but not followed or included in byte totals. Git's own
files can change after the snapshot, so these are not remote repository size
figures. The chezmoi count is `null` when the tool is unavailable. Backup
refuses an existing uncommitted `state.yml`, rather than overwriting it.

> **Privilege Escalation:** Interactive runs prompt for `sudo` during Ansible check mode and again before applying. A failed check aborts execution. Non-interactive/scheduled runs require passwordless `sudo` authorization. `firewalld` exports require `sudo`; reading a protected allowlisted file and changing user-file ownership may also require it. Failed authorization stops the operation.
> The latter file operations use `sudo -A`; configure a sudo askpass helper for interactive authorization if passwordless access is unavailable.

> **Using `make backup-reset`:** Intended for debugging. Preview with `make backup-reset DRY_RUN=1`. After mandatory interactive confirmation (enforced even with `YES=1`), it replaces the configured remote branch with an orphan commit containing only `config/machines/*.yaml` via `--force-with-lease`, then removes other local files in the default `.backup-repo`. It refuses staged changes and does not affect custom `REPO_DIR` paths or other branches.

---

## Configuration

### Environment Variables (`.env`)

Copied from `.env.example` and ignored by Git. Scripts parse this file strictly as `KEY=VALUE` pairs—it is never sourced as shell code.

* `GIT_BRANCH` — Target branch in the private backup repository.
* `REPO_DIR` — Path to the backup checkout (defaults to `.backup-repo/`).
* `SYNC_SCHEDULE` — Systemd `OnCalendar` schedule expression.
* `BACKUP_OWNER` — Target owner for restored dotfiles and Flatpak overrides. Defaults to the user running the command or systemd user service. Set it in `.env` for scheduled runs; an environment variable overrides `.env`.
* `DRY_RUN` — Set to `1` to default to preview mode.

> **Security:** Never store Git tokens or credentials in `.env`.

### Git Credentials & Authentication

For a new or empty backup checkout, copy [`git-cred.example`](https://www.google.com/search?q=./git-cred.example) to a private location (e.g., `/home/<user>/backup-git-config`) and replace the placeholder values:

```ini
[core]
    repositoryformatversion = 0
    filemode = true
    bare = false
    logallrefupdates = true
[user]
    name = YOUR_NAME
    email = YOUR_GITHUB_NOREPLY_ADDRESS #see: https://docs.github.com/en/account-and-profile/setting-up-and-managing-your-github-profile/about-your-github-profile#setting-your-commit-email-address
[remote "origin"]
    url = [https://YOUR_TOKEN@github.com/YOUR_GITHUB_USERNAME/YOUR_PRIVATE_REPO.git](https://YOUR_TOKEN@github.com/YOUR_GITHUB_USERNAME/YOUR_PRIVATE_REPO.git)
    fetch = +refs/heads/*:refs/remotes/origin/*
[branch "main"]
    remote = origin
    merge = refs/heads/main
    vscode-merge-base = origin/main

```

**Requirements:**

* Replace all placeholders with literal values (Git does not expand shell variables).
* Your GitHub Personal Access Token requires **Contents: Read and Write** permissions.
* Token-only URLs automatically use `x-access-token` as the HTTPS username; `https://USERNAME:TOKEN@github.com/...` is also supported. URL-encode special characters.
* Match the `[branch "..."]` section to `GIT_BRANCH`.
* Restrict permissions and verify your Git identity before initializing:

```sh
chmod 600 /home/your-user/backup-git-config
git config --file /home/your-user/backup-git-config user.name "Your Name"
git config --file /home/your-user/backup-git-config user.email "you@example.com"
make backup-init BACKUP_GIT_CONFIG=/home/your-user/backup-git-config

```

`make backup-init` verifies non-interactive read access and copies the config into `.git/config` with `0600` permissions. Network output is suppressed to prevent token leakage in logs.

> **Security Warning:** Tokens are stored in plaintext in both the source config and `.git/config`. Never commit or share either file, and only import trusted Git configs (Git configuration can execute arbitrary commands). Each machine should maintain its own local config and token.

**Upgrading legacy backups:** If migrating a backup created by an older version, verify and update `origin` in the backup's `.git/config`, enforce `chmod 600`, remove obsolete `GIT_REPO_URL` and `GIT_SSH_KEY` entries from `.env`, and explicitly opt in:

```sh
git -C /absolute/path/to/backup config --local backupSync.useOrigin true
make backup-init

```

### Per-Machine Configuration

Each machine is uniquely identified by the **first 12 characters of the SHA-256 hash of its machine ID** (`/etc/machine-id`, falling back to `/var/lib/dbus/machine-id`). The raw machine ID is never committed, and changing the hostname does not affect config resolution.

> **Cloned Machines:** Ensure every machine has a unique ID. If neither file contains a valid ID, generate one with `uuidgen | tr -d '-'` and install it in `/etc/machine-id`. Do not overwrite an existing valid machine ID.

`make register-machine` creates `.backup-repo/config/machines/<hash>.yaml` from `config/machines/example.yaml`. Settings override shared defaults defined in `config/common.yaml`. Sync commands will abort if no config exists for the current machine.

**Available Options:**

* `machine_name` — Human-readable display name.
* `role` — `source` (export only), `target` (apply only), or `both`.
* `sync.*` — Boolean toggles for `dnf`, `flatpak`, `snap`, `vscode_extensions`, `dotfiles`, `gnome_settings`, `system_services`, `firewalld`, `selinux`, `etc_files`, and `browsers`.
* `browsers.<chrome|firefox|tor|edge>` — `enabled` and `profile_paths` (see [Browsers](#browsers)).
* `dnf` — `extra_packages`, `exclude_packages`, `restore_exclude_packages`, `absent_packages`.
* `flatpak` — `installation` (`user` | `system`), `extra_apps`, `exclude_apps`, `sync_app_data`.
* `etc_allowlist` & `dotfile_excludes` — Fine-grained inclusion/exclusion lists.
* `config/dotfiles.yaml` — Project-wide list of individual home files to add to chezmoi during export.
* `config/private.yaml` — Project-wide list of non-secret files and directories for manual USB transfer.

**Supported YAML Subset:** Parsed by `scripts/config.py` using the Python 3 standard library (no PyYAML required). Supports 2-space indented nested maps, booleans, numbers, plain/quoted strings, inline lists (`[a, b]`), block lists (`- item`), and `#` comments. Anchors, multiline strings, and tabs are not supported.

To skip package names only when restoring on a particular PC, add patterns
to that PC's machine config:

```yaml
dnf:
  restore_exclude_packages:
    - "kmod-nvidia-*"
```

Patterns match the whole package name and support `*`, `?`, and character
classes such as `[0-9]`. They apply to exported and extra packages requested
for installation, but do not change exports or uninstall packages. DNF may
still install a matching package as a dependency. The existing
`exclude_packages` setting continues to use exact names for export and restore.

---

## Synchronization Scope

### What Is Synced

* **DNF:** User-installed packages (`dnf repoquery --userinstalled`) and groups. Apply configures EPEL, CRB and exported COPRs, and adds missing third-party `.repo` files before installing packages. Existing repository files are never overwritten; Rocky and EPEL files are not copied from the backup. Review third-party repository URLs and signing settings before restoring: they are trusted when installed. Repository signing keys and locally installed RPMs are not restored automatically and may require manual setup. The Ansible preview lists packages but checks their availability only during apply, after repositories are configured.
* **Flatpak:** Remotes, applications (with scope and origin), and per-app overrides (including Flatseal). Runtimes are omitted as they pull automatically. App data (`~/.var/app/<id>`) syncs only for IDs listed in `flatpak.sync_app_data`, excluding caches and OSTree directories.
* **Snap:** Enabled by default for export when `snap` is present; not automatically replayed on apply. Set `sync.snap: false` to disable. *(Note: Snap strict confinement relies on AppArmor and may be degraded under Rocky's SELinux.)*
* **VS Code:** Installed extension IDs (replayed sequentially; does not replace VS Code Settings Sync).
* **Developer Tooling:** Package lists for `pipx`, `uv tool`, `npm`, `pnpm`, and `cargo` (when installed).
* **System Layer:** Systemd unit states (`enabled`/`disabled`/`masked`), permanent `firewalld` zones, local SELinux customizations, `sysctl.d` drop-ins, `tuned` profile, user crontab, fonts/themes inventory, and files listed in `etc_allowlist`.
* **GNOME:** `dconf dump` output with host-specific, display, and recent-file keys pruned.
* **Dotfiles:** Explicitly tracked files managed via `chezmoi` (see `dotfiles/README.md`).
* **Browsers:** Settings, bookmarks, and extension lists for Chrome, Edge, Firefox, and Tor Browser (see below).

### Browsers

Set `sync.browsers: false` to disable all of them, or `browsers.<name>.enabled: false` for one. Default profile locations for DNF, Snap, and Flatpak installs are listed in [`config/machines/example.yaml`](config/machines/example.yaml); `profile_paths` replaces them. When several profiles exist, only the most recently used one is synced, and it can be restored into a differently packaged install.

| Browser | Synced | Limits |
| --- | --- | --- |
| Chrome, Edge | Bookmarks, selected preferences, extension list | Homepage, search engine, and startup pages are protected by the browser and not synced. |
| Firefox, Tor | Selected preferences, bookmarks backup, `userChrome.css`, `userContent.css`, file handlers, containers, extension list | Bookmarks are restored manually: apply writes `synced-bookmarks.jsonlz4` into the profile; load it with *Manage Bookmarks → Import and Backup → Restore → Choose File*. |

* Passwords, cookies, history, and sessions are never exported. Bookmarks and settings are stored **unencrypted** in the private repository.
* Extensions are listed for reference and not reinstalled.
* Close the browser before `make apply`; a running browser is skipped and its incoming changes are not overwritten by export.
* Firefox writes its bookmarks backups periodically (about daily), so new bookmarks may sync with a delay.
* Apply restores only changes received since this machine last synced. If both machines changed the same file, the incoming one wins and the local copy is saved under `backups/`.
* With `role: both`, declining a restore keeps export of that file paused until it is applied.

### File Permissions

Exports record permission bits and source owner/group names in JSON alongside
the files. On apply, allowlisted `/etc` files and firewalld zone files retain
their source owner; dotfiles and Flatpak overrides use `BACKUP_OWNER`, or the
current service user by default. The restored group is the selected owner's
primary group. The owner and its primary group must exist on the target.
Tracked dotfile symlinks retain their ownership without changing their targets.
ACLs, extended attributes and SELinux labels are not included in this metadata.

Existing backups need a fresh `make export` and `./scripts/git-sync.sh push`
on the source before applying: missing permission metadata fails explicitly
rather than guessing. Allowlisted `/etc` entries must be regular files, not
symlinks. `BACKUP_OWNER` does not change the service account or its home
directory; that account must still be able to read and update the managed
files and backup checkout.

### What Is Never Synced

| Excluded Category | Rationale |
| --- | --- |
| `~/.cache`, app caches, `/var`, logs | Large, volatile, and automatically regenerated. |
| `machine-id`, SSH host keys | Unique machine identity. |
| `/etc/fstab`, hostname, NetworkManager, `resolv.conf` | Hardware- and network-specific configuration. |
| Full browser profiles (passwords, cookies, history) | Sensitive and binary; use native browser sync. Only the [items above](#browsers) are synced. |
| GPU / driver configurations | Hardware varies across machines. |
| Plaintext SSH / GPG private keys | Each host should generate its own keys; secrets must use chezmoi age/GPG encryption. |

### Package Removals

Synchronization is **additive by default**. Removing a package from Machine A will not uninstall it on Machine B. To remove a package across all machines, explicitly add it to `dnf.absent_packages` in your configuration.

---

## Private files for USB transfer

List non-secret files and directories in the project's `config/private.yaml`.
Directories are copied recursively, including empty directories:

```yaml
files:
  - ~/Documents/example.txt
  - ~/Documents/work
```

`make backup` copies them to `.backup-repo/.git/rocky-sync-private/`, preserving
their paths relative to your home directory. Directory contents are merged
during backup and restore; restore never overwrites existing local files.
Symlinks, special files, and nested paths that match the sensitive-path rules
are rejected. This Git-internal folder is not
tracked or pushed. If `REPO_DIR` is customized, use its `.git/rocky-sync-private/`
instead. Git worktrees and checkout layouts where `.git` is not a directory
are not supported for private files.

Copy **only** the `rocky-sync-private` folder to a secure USB device and place
it in the other machine's backup checkout `.git/` directory. Do not copy the
whole `.git` directory: it contains Git configuration and credentials. Ensure
the copied folder is accessible only to your user (`chmod 700` on the folder).
The files are unencrypted; protect the USB device accordingly.

With the same list on the destination, `make restore` restores listed files and
directories after the normal restore. Missing private folders or paths are
skipped with a warning, and existing local files are never overwritten. Backup
also skips missing local paths; any older private copy remains. Removing an
entry from the list does not delete its existing private copy. Files are stored
and restored with mode `0600`; directories created by this feature use `0700`. `make sync`,
`make export`, and `make apply` do not transfer these private files.

List only non-secret regular files and directories inside your home directory;
symbolic links, special files, common sensitive paths, and cache paths are
rejected. Never list passwords, cookies, browsing history, keys, or caches.
Filename checks cannot guarantee that file contents are safe.

## Managing Dotfiles with chezmoi

`chezmoi` tracks only files you explicitly add, storing their source state in `.backup-repo/dotfiles/`.
To add the same selected files automatically on every machine, edit the project's
`config/dotfiles.yaml`:

```yaml
files:
  - ~/.config/mimeapps.list
  - ~/.bashrc
```

Paths may be home-relative or absolute paths inside the home directory. Only
individual regular files are supported; directories and paths through symlinks
are rejected. Missing files produce a warning and are skipped. The list is
additive: removing an entry does not remove it from chezmoi. Existing managed
files are not re-added as new entries. If needed, export creates the chezmoi
source when adding the first file. `sync.dotfiles: false` disables this behavior.
Share the project configuration between machines to use the same list.

List only non-secret files. Common secret, browser-profile, and cache paths are
rejected, and chezmoi scans newly added files for secrets; these checks cannot
guarantee that a file contains no sensitive information. Never list passwords,
cookies, history, keys, or caches.

```sh
# Initialize once per machine from the project root
chezmoi init --source="$PWD/.backup-repo/dotfiles"

# Add files individually on your primary machine
chezmoi add ~/.bashrc
chezmoi add ~/.config/myapp/settings.ini

# Inspect tracked files and repository status
chezmoi managed
git -C .backup-repo status --short

```

* **Updating:** `make backup`, `make export`, and `make sync` add files from the global list and run `chezmoi re-add` during export. You can also update single files manually with `chezmoi re-add ~/.bashrc` and inspect changes via `git -C .backup-repo diff -- dotfiles/`.
* **Applying:** Use `chezmoi diff` and `chezmoi apply` for dotfiles alone, or run `make apply` to preview and apply them alongside system settings.
* **Empty backup:** If the dotfiles source directory does not exist, apply and export skip chezmoi. Initialize it and add files as shown above to start syncing dotfiles.
* **Disabling:** Set `sync.dotfiles: false` in a machine's YAML config to skip chezmoi during `make apply` and `make sync` without deleting already-managed files.

> **Best Practice:** Never add entire directories like `~/.config`, caches, browser profiles, or unencrypted secrets. Configure chezmoi encryption with `age` or `GPG` before tracking sensitive files.

---

## Extending with Custom Ansible Tasks

Add custom tasks under the `tasks:` section of `system/site.yml` using built-in Ansible modules (`ansible.builtin.*`):

```yaml
- name: Install an optional example package
  ansible.builtin.dnf:
    name: example-package
    state: present
  when: sync.example_feature | default(false)

```

1. Register the toggle (`example_feature: false`) under `sync:` in both `config/common.yaml` and `config/machines/example.yaml` to keep it disabled by default.
2. Enable it per machine by setting `sync.example_feature: true` in that machine's private `config/machines/<hash>.yaml`.
3. Reference exported state files via the `state_dir` playbook variable, adding a corresponding exporter in `scripts/` if needed.
4. Prefer idempotent modules over raw shell commands so `make diff` (`--check --diff`) produces accurate previews.

---

## Safety & Safeguards

* **Dry-Run Everywhere:** Every target supports `DRY_RUN=1`; always preview with `make diff` before `make apply`.
* **Check-Before-Apply:** Ansible runs `--check --diff` and displays pending changes before modifying the system.
* **Automatic Backups:** Overwritten files are backed up with timestamps in `backups/` (outside the Git repository).
* **Concurrency Locking:** `flock` prevents overlapping sync executions.
* **No Destructive Git Operations:** Merge conflicts halt synchronization and list affected files. Changes are never auto-merged or force-pushed during normal operation.
* **Log Rotation:** Execution logs rotate in `logs/sync.log` (gitignored).

---

## Troubleshooting

* **Git merge conflict on pull:** Both machines modified the same state file. Open the reported files in the backup repo, resolve the conflicts (lists are sorted to keep diffs minimal), commit, and re-run `make sync`.
* **Systemd timer fails on `sudo`:** Scheduled runs use `sudo -n` to avoid hanging on password prompts. Run `make apply` interactively, or configure a scoped passwordless `sudo` policy for the Ansible commands after evaluating the security impact.
* **Package no longer available in repos:** The DNF apply stops with an error. Verify the repository and signing keys, or exclude unavailable packages with `dnf.restore_exclude_packages` on the receiving machine.
* **`chezmoi` or `ansible-core` missing from EPEL:** Verify availability with `dnf search chezmoi`. If EPEL 10.3 lags behind, install the official static binary from [chezmoi.io](https://www.chezmoi.io/).
* **Unregistered machine error:** Run `make register-machine`, configure the generated YAML file, and re-run `make sync`.

---

## Repository Layout

```text
Makefile            CLI entry point and targets (`make help` is default)
.env.example        Template for local environment configuration
config/             Shared defaults (`common.yaml`) and machine config template
scripts/            Modular Bash scripts per task and shared helpers (`lib.sh`)
system/site.yml     Local Ansible playbook for system-level state
.backup-repo/       Git ignored private checkout (machine configs, dotfiles, state)

```

```
