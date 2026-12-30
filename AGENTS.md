# AGENTS.md

`rocky-sync`: syncs packages, system settings, dotfiles and browser settings
between Rocky Linux 10.3 machines through a separate **private** Git repository.
Bash + Make, Ansible, chezmoi and stdlib-only Python. See [README.md](README.md).

## Safety

- `make sync`, `make apply`, `make export` and `make backup-reset` act on the
  real machine or push to a real remote. Do not run them to test a change; use
  `make test` with temporary directories. `backup-reset` rewrites remote history.
- `make diff` changes nothing but runs Ansible check mode with sudo.
- Never read, print or commit `.env`, `*-cred` files, or anything from the backup
  checkout (`.backup-repo/` or `REPO_DIR`).
- Machine state belongs in the backup checkout, never in this project.
- Never export passwords, cookies, history, keys or caches.

## Layout

| Path | Contents |
| --- | --- |
| `Makefile` | Entry points; each target needs a `## description` |
| `scripts/lib.sh` | Shared helpers: logging, `.env`, config, dry run, file writes |
| `scripts/export-*.sh` | One exporter per area, listed in `scripts/export.sh` |
| `scripts/apply.sh`, `system/site.yml` | Restore: user layer and system layer |
| `scripts/browsers.py` | Browser export and restore |
| `scripts/permissions.py` | Capture and restore file ownership and modes |
| `config/common.yaml` | Defaults for all machines |
| `config/machines/example.yaml` | Template for per-machine overrides |
| `state/`, `dotfiles/` | Documentation only here; data lives in the backup checkout |

## Testing

```sh
make test                        # full suite
python3 scripts/test-browsers.py # one area; also test-permissions.py
bash scripts/test-git-sync.sh    # also test-ansible-state.sh
```

`make test` skips ShellCheck if it is not installed; say so when reporting.

Some tests copy selected scripts into a temporary project (see `scripts/test.sh`
and `scripts/test-permissions.py`). If a copied script gains a dependency, add it
to those copy lists.

## Conventions

- Target DNF4; do not use `dnf5` commands.
- Python uses the standard library only. No PyYAML.
- Bash scripts use `set -euo pipefail`, source `lib.sh`, then call `load_env`.
  Make new executable scripts `chmod +x`.
- Reuse `log`, `warn`, `die`, `have`, `run`, `write_file` and `backup_file`.
- Honor `DRY_RUN=1` for every change, and keep unattended runs (no TTY, systemd
  timer) from blocking on a prompt. `confirm` answers yes without a TTY.
- A disabled section or missing tool is skipped, not treated as an error.
- Apply is additive. Packages are removed only through `dnf.absent_packages`.
  Back up a file before overwriting it.
- `make sync` applies before it exports, so restore logic must not overwrite
  local changes that have not been exported yet.
- YAML is read by `scripts/config.py`, which supports only a subset: two-space
  indent, scalars, inline lists and block lists. No anchors or multiline strings.

## Changing configuration or scope

A new `sync.*` toggle or setting goes in `config/common.yaml`,
`config/machines/example.yaml` and `README.md`. A new exporter also goes in
`scripts/export.sh`, `scripts/apply.sh` (if restorable) and `state/README.md`.
