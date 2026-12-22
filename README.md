# rocky-sync

Sync two computers, both running **Rocky Linux 10.3**, through one
**private backup repo**. The project code stays in a separate upstream
checkout. Installed packages, system settings and app config
travel as plain-text lists — never binaries, never caches.

- **chezmoi** — dotfiles, app config, GNOME settings, encrypted secrets
- **Ansible** (run locally) — repos, DNF, Flatpak, services, firewalld,
  SELinux, allowlisted `/etc` files
- **Bash scripts + a Makefile** — the glue, in `scripts/`

There is no single tool that does all of this well on Rocky 10; this is
the smallest combination that covers it. Rocky 10 ships **DNF4** as the
default `dnf` (not dnf5), and this project only uses DNF4-safe commands.

## Quick start

```sh
make help            # always start here (plain `make` does the same)
```

### PC 1 (the machine that is already set up how you like it)

Prepare a trusted Git config as described in [Git config setup](#git-config-setup),
then:

```sh
# Clone this project from its upstream repository, then enter its directory.
# Create a separate PRIVATE Git repo.
cp .env.example .env
#    edit .env: set the backup branch and optional REPO_DIR
make install-dep DRY_RUN=1   # preview dependency installation
make install-dep             # EPEL+CRB, git, ansible-core, chezmoi, flatpak, jq
make backup-init BACKUP_GIT_CONFIG=/absolute/path/to/backup-git-config
make register-machine        # creates .backup-repo/config/machines/<hash>.yaml
#    edit that file: machine_name, role, what to sync, excludes
chezmoi init --source="$PWD/.backup-repo/dotfiles"
chezmoi add ~/.bashrc        # add dotfiles deliberately, one by one
make sync DRY_RUN=1          # preview the whole sync
make sync                    # pull, apply, export, commit, push
```

Supply the config only on the first setup of a new or empty backup directory.

If `REPO_DIR` is set in `.env`, use that path instead of
`.backup-repo` in the commands above and below. It must be a separate,
dedicated checkout, not the project checkout. A relative path is
relative to the project directory.

`make backup-init` prepares the private backup repository separately from
the project code on its first run; later runs update that backup checkout.
It creates the backup folder if necessary, but does not itself back up or
restore the PC: `make sync` does that using the enabled settings. If the
remote has no refs, it creates and pushes an initial empty commit on
`GIT_BRANCH`; a nonempty remote must already have that branch.
On a fresh backup, missing exported lists are treated as empty until an
export creates them.

### PC 2 (the machine to bring into line)

Prepare a trusted Git config for this PC, then:

```sh
git clone <upstream-project-url> rocky-sync && cd rocky-sync
cp .env.example .env         # set the same GIT_BRANCH
make install-dep
make backup-init BACKUP_GIT_CONFIG=/absolute/path/to/backup-git-config
make register-machine        # this PC gets its own config file
chezmoi init --source="$PWD/.backup-repo/dotfiles"
make diff                    # run Ansible check mode and show diffs; change nothing
make sync                    # apply PC 1's state, export, commit, push
```

### Updating project tasks

Commit and push changes to the project repository as usual. On each
target PC, update the project checkout with `git pull --ff-only` from
the project directory. This updates tasks and scripts without pulling
backup data into the project or changing `.env`. Run `make diff` before
`make sync` to preview the updated tasks.

`make sync` pulls and pushes the backup checkout's `origin`, not the
project checkout's `origin`. It stages only
`state/`, `dotfiles/` and `config/machines/` in the backup checkout.
Review sensitive data before adding it. The private repo should be
dedicated to this backup.

For an existing combined project-and-backup checkout, first preserve a
copy. Create a separate private backup repository, run `make backup-init`,
then copy the existing machine configs, generated `state/`, and managed
dotfiles into the corresponding directories in the private checkout.
Review them before syncing; do not copy the example README files as
chezmoi source. Reinitialize chezmoi to use the private `dotfiles/` path.
Existing private repositories containing project code are not cleaned
or rewritten automatically.

### Run it on a schedule

```sh
make install-systemd         # systemd user timer running `make sync`
make uninstall-systemd       # remove it again
```

The schedule comes from `SYNC_SCHEDULE` in `.env` (systemd `OnCalendar`
syntax, e.g. `daily` or `*-*-* 09:00`). The timer is a **user** timer
with `Persistent=true` and a randomised delay. For it to run while you
are logged out: `sudo loginctl enable-linger $USER` (once).

## Make targets

Run `make help` — it is generated from the Makefile itself, grouped,
with examples, and shows this PC's machine-id hash, config file and
`.env` status. Plain `make` prints help and changes nothing.

| Target | What it does |
|---|---|
| `make sync` | Pull → apply → export → commit + push |
| `make export` | Export this PC's lists into the repo, no push |
| `make apply` | Apply repo state here (Ansible `--check --diff` first) |
| `make diff` | Run Ansible check mode and show diffs; change nothing |
| `make status` | This PC, its config, repo and timer state |
| `make install-dep` | Install dependencies (idempotent) |
| `make backup-init` | Initialize from a Git config or update the backup checkout |
| `make git-auth` | Show Git token setup guidance |
| `make register-machine` | Create this PC's config from the example |
| `make install-systemd` | Install + enable the sync timer |
| `make uninstall-systemd` | Remove the timer |
| `make test` | bash -n, shellcheck if present, help completeness, dry-runs |
| `make help` | Help (default goal) |

Every target accepts `DRY_RUN=1` (preview only). `YES=1` skips
confirmation prompts. Examples: `make sync DRY_RUN=1`, `make apply YES=1`.
Messages use color on supported terminals; set `NO_COLOR=1` to disable it.

When run interactively, Ansible prompts for the sudo password for its check
and, if approved, again for the apply. A failed check stops the command.
Scheduled or other non-interactive runs cannot prompt and require sudo
authorization available without a password prompt. Firewalld export also
uses terminal sudo rather than a graphical authorization prompt; if it
cannot obtain authorization, the export fails instead of saving an empty list.

## Configuration

### `.env` (gitignored, from `.env.example`)

`GIT_BRANCH`, `REPO_DIR` (empty = `.backup-repo/`), `SYNC_SCHEDULE`, `DRY_RUN`.
Scripts parse it as plain `KEY=VALUE` — it is never sourced as shell
code. Do not put your token in `.env`. Run `make git-auth` for a summary.

### Git config setup

When creating a **new or empty** backup checkout, set the desired
`GIT_BRANCH` and `REPO_DIR` in `.env`. Create a private copy of
[git-cred.example](./git-cred.example), for example
`/home/your-user/backup-git-config`, and replace its placeholders:

```ini
[core]
    repositoryformatversion = 0
    filemode = true
    bare = false
    logallrefupdates = true
[user]
    name = YOUR_NAME
    email = YOUR_GITHUB_NOREPLY_ADDRESS
[remote "origin"]
    url = https://YOUR_TOKEN@github.com/YOUR_GITHUB_USERNAME/YOUR_PRIVATE_REPO.git
    fetch = +refs/heads/*:refs/remotes/origin/*
[branch "main"]
    remote = origin
    merge = refs/heads/main
    vscode-merge-base = origin/main
```

Git does not expand shell variables such as `$user` or `$token` in this file:
replace the placeholder text with the actual values. For a GitHub no-reply
address, use the address shown in your GitHub email settings. The
`vscode-merge-base` entry is optional.

The GitHub personal access token needs repository contents read and write
access. For token-only URLs, the sync scripts supply
the token as the HTTPS password using `x-access-token` as the username.
`https://YOUR_USERNAME:YOUR_TOKEN@github.com/...` also works. URL-encode any
special characters in the username or token. Match the branch section to
`GIT_BRANCH`. Set `user.name` and `user.email` to your Git commit identity
(or configure both globally); these are required to create commits. Protect
the source file and, if needed, add your identity to it:

```sh
chmod 600 /home/your-user/backup-git-config
git config --file /home/your-user/backup-git-config user.name "Your Name"
git config --file /home/your-user/backup-git-config user.email "you@example.com"
```

Then run:

```sh
make backup-init BACKUP_GIT_CONFIG=/home/your-user/backup-git-config
```

The command verifies non-interactive **read access** to the branch and
copies the config into the new checkout's `.git/config` with owner-only
permissions. When the remote is empty, it also creates and pushes an
initial commit, requiring token write access and matching fetch and push
URLs. It refuses to create the branch on a nonempty remote, and does not
otherwise verify push permission. Later runs of
`make backup-init` and `make sync` use that checkout's `origin`; no
`BACKUP_GIT_CONFIG` argument is needed. The supplied config is never
installed over an existing checkout. `DRY_RUN=1` does not contact the
remote or verify credentials. Network command output is suppressed in
this mode to avoid logging the token; failures report what to check.

The token is stored in plaintext in both config files. Anyone who can
read them can use it. Git may also expose the URL to other local users in
process arguments, or in output when commands are run manually or with
tracing. Never commit or share either config. Only import a config you trust: Git config
can execute commands. Relative include paths may resolve differently after
the config is copied. Each PC needs its own local config and access.

For an existing backup created by an older version, first verify its
`origin`: it may differ from the URL previously configured in `.env`.
Edit the backup checkout's `.git/config` privately to set the intended
HTTPS `origin` URL with the token, remove or update any `pushurl`,
and run `chmod 600` on the config. Remove obsolete `GIT_REPO_URL` and
`GIT_SSH_KEY` lines from `.env`, then explicitly enable the verified origin:

```sh
git -C /absolute/path/to/backup config --local backupSync.useOrigin true
make backup-init
```

The application checks the URL format, not whether the password is actually
a personal access token. Git's own configuration and URL rewrites still apply.

### Per-PC config: `.backup-repo/config/machines/<hash>.yaml`

Each PC is identified by a **sha256 hash (first 12 chars) of its machine
ID**: `/etc/machine-id` is preferred, with `/var/lib/dbus/machine-id`
used if the first is missing, unreadable, or unusable. The raw machine ID
is never committed. The hostname is only a default display name; changing
it does not change which config is used.

If neither file has a usable ID, generate a unique one with
`uuidgen | tr -d '-'` and ask your system administrator to place it in
`/etc/machine-id`. Do not replace a valid existing machine ID: other
system services may rely on it. Cloned machines must have distinct IDs.

`make register-machine` creates the file in the private checkout from
the project's `config/machines/example.yaml`; the project checkout's
`config/common.yaml` holds shared defaults that per-PC config overrides.
If no config exists for this PC,
every sync command stops and tells you to register — it never guesses.

Per-PC options: `machine_name`, `role` (`source` = export only,
`target` = apply only, `both`), `sync.*` section toggles (`dnf`,
`flatpak`, `snap`, `vscode_extensions`, `dotfiles`, `gnome_settings`,
`system_services`, `firewalld`, `selinux`, `etc_files`),
`dnf.extra/exclude/absent_packages`, `flatpak.installation`
(`user`|`system`), `flatpak.extra/exclude_apps`,
`flatpak.sync_app_data`, `etc_allowlist`, `dotfile_excludes`.

**YAML subset supported** (parsed by `scripts/config.py`, python3
stdlib only — no PyYAML needed): nested maps with 2-space indent,
`true`/`false`, numbers, plain or quoted strings, inline lists
`[a, b]`, block lists with `- item`, `#` comments. No anchors, no
multiline strings, no tabs.

## Adding Ansible tasks

The system playbook is `system/site.yml`. Add tasks under its `tasks:`
list, using built-in Ansible modules (`ansible.builtin.*`). For example:

```yaml
- name: Install an optional example package
  ansible.builtin.dnf:
    name: example-package
    state: present
  when: sync.example_feature | default(false)
```

The `when` condition makes the task configurable. Add its toggle under
`sync:` in both `config/common.yaml` and
`config/machines/example.yaml`:

```yaml
example_feature: false
```

This keeps the feature off by default. To enable it on one PC, set
`sync.example_feature: true` in that PC's
the private checkout's `config/machines/<hash>.yaml`; set it to `false` to disable it. For a
feature with multiple tasks, gate each task with the same condition.
The merged config is passed to Ansible by `scripts/apply.sh`.

Tasks can use config values or exported files under the backup's `state/` (the
playbook already defines `state_dir`). If a task needs a new value
collected from a PC, add or update an exporter under `scripts/` too.
Prefer idempotent modules over raw commands: Ansible's `--check --diff`
preview can show changes for modules that support check mode, while
command-based tasks may be skipped or may not provide a useful diff.
Run `make diff` to preview, then `make apply` to apply changes.

## What syncs

- **DNF**: manually-installed packages only
  (`dnf repoquery --userinstalled`), groups recorded separately.
  Repos are enabled **before** packages: EPEL + CRB, COPRs, third-party
  `.repo` reference copies (GPG keys come from release packages;
  `rocky.repo` is never touched). Packages installed from local `.rpm`
  files cannot replay by name — they land in
  `state/dnf/local-rpms-manifest.txt` for you to handle by hand.
- **Flatpak**: remotes, apps with scope + origin, per-app overrides
  (incl. Flatseal). Runtimes auto-pull, so they are not listed.
  `~/.var/app/<id>` data syncs only for apps in `flatpak.sync_app_data`,
  always excluding cache dirs. OSTree dirs are never copied.
- **Snap**: enabled by default; exports the installed Snap list when
  `snap` is available. The list is not automatically replayed on apply.
  Set `sync.snap: false` in a machine's config to disable export. Existing
  machine configs with `sync.snap: false` must be changed to enable it.
  Snap strict confinement is AppArmor-based and may be degraded on Rocky,
  which uses SELinux.
- **VS Code**: extension ID list, replayed by installing each.
  (Not Settings Sync — one method only.)
- **pipx / uv tool / npm / pnpm / cargo**: lists, if the tool exists.
- **System**: systemd units (enabled/disabled/masked), firewalld
  permanent zones, SELinux **local** customisations only, `sysctl.d`
  drop-ins, tuned profile, user crontab, fonts/themes list, and only
  the `/etc` files in your `etc_allowlist`.
- **GNOME**: `dconf dump` with host/display/recent-files keys pruned.
- **Dotfiles**: chezmoi, see `dotfiles/README.md`.

## Using chezmoi for dotfiles

chezmoi manages only the files you explicitly add. Its source copy lives
in the private backup's `dotfiles/`; `chezmoi apply` writes those files into your home
directory. It does not copy or sync your whole home directory.

### Set up and choose files

Run this once on each PC, from the root of this repository:

```sh
chezmoi init --source="$PWD/.backup-repo/dotfiles"
```

On the PC whose settings you want to share, add files individually:

```sh
chezmoi add ~/.bashrc
chezmoi add ~/.config/myapp/settings.ini
chezmoi managed                 # list files chezmoi tracks
git -C .backup-repo status --short  # see the new source files
```

`chezmoi add` copies the current file into chezmoi's source state; it
does not remove the file from its normal location. Paths are encoded in
the source tree: for example, `~/.bashrc` becomes `dot_bashrc`, and
`~/.config/myapp/settings.ini` becomes
`dot_config/myapp/settings.ini`.

Add only files you understand and want to share. Do not add whole
directories such as `~/.config`, caches, browser profiles, or private
keys. Never store a secret as plain text: configure chezmoi encryption
with age or GPG before adding secret files.

### Update and apply files

If you edit a managed file in your home directory, `make sync` runs
`chezmoi re-add` during export to refresh its source copy. You can do
that for one file manually as well:

```sh
chezmoi re-add ~/.bashrc
git -C .backup-repo diff -- dotfiles/  # review the source change
```

On another PC, initialize chezmoi, preview its changes, then apply:

```sh
chezmoi init --source="$PWD/.backup-repo/dotfiles"  # once on this PC
chezmoi diff                            # preview dotfile changes
chezmoi apply                           # apply only the dotfiles
```

Alternatively, `make apply` previews chezmoi changes and asks before
applying them along with the other enabled system settings. Set
`sync.dotfiles: false` in this PC's private `config/machines/<hash>.yaml` to
skip chezmoi during `make apply` and the automatic `make sync` export.
This does not delete files already managed by chezmoi.

## Removals

Applying is **additive only**. A package disappearing from PC 1's list
never removes it from PC 2. To remove something everywhere, add it to
`dnf.absent_packages` in config — that is the only removal path.

## Never synced (and why)

`~/.cache` and every cache dir (huge, regenerable) · `/var`, logs ·
machine-id, SSH host keys (machine identity) · `/etc/fstab`, hostname,
NetworkManager connections, `resolv.conf` (per-machine hardware/network)
· browser profiles (use the browser's own sync) · GPU/driver config
(hardware may differ) · plain-text SSH/GPG private keys (each PC gets
its own SSH key; secrets travel only age/GPG-encrypted via chezmoi).

## Safety

- `DRY_RUN=1` on everything; `make diff` before `make apply`.
- Ansible always runs `--check --diff` first and shows you the diff.
- Files are backed up (timestamped, in `backups/`, outside the repo)
  before being overwritten.
- A `flock` lock stops two syncs running at once.
- Git conflicts stop the sync and name the files. Nothing is ever
  force-pushed or auto-merged.
- Logs rotate in `logs/sync.log` (kept out of git).

## Troubleshooting

- **Git conflict on pull** — both PCs changed the same list. Open the
  named files in the repo, resolve, commit, re-run `make sync`.
  Lists are sorted, so conflicts are usually trivial.
- **Timer run fails on sudo** — system changes need sudo, and the timer
  uses `sudo -n` so it never hangs on a password. Run `make apply`
  interactively, or configure a suitable non-interactive sudo policy for
  the Ansible commands after assessing the security implications.
- **A package no longer exists** — Ansible reports it and continues
  where it can. Remove it from the exporting PC or add it to
  `dnf.exclude_packages` on the receiving PC.
- **`chezmoi`/`ansible-core` not found in EPEL** — exact EPEL 10.3
  package versions were not verified on a live Rocky 10.3 machine when
  this was written. Check `dnf search chezmoi`; chezmoi also ships a
  static binary from chezmoi.io if EPEL lags.
- **No config for this PC** — run `make register-machine`, edit the
  file it creates, then `make sync`.

## Layout

```
Makefile            targets (make help is the default)
.env.example        copy to .env, fill in your private repo
config/             shared defaults + example machine config
scripts/            one bash script per job, lib.sh shared helpers
system/site.yml     Ansible playbook for the system layer
.backup-repo/       ignored private checkout: machine config, dotfiles, state
```
