# dotfiles/ — chezmoi source directory

This file documents the [chezmoi](https://www.chezmoi.io/) source state.
The actual source is in the private backup checkout's `dotfiles/` directory.
Dotfiles and app config live there in chezmoi's naming scheme
(`dot_bashrc` → `~/.bashrc`, `dot_config/` → `~/.config/`, and so on).

First-time setup on PC 1:

```sh
make backup-init
chezmoi init --source="$PWD/.backup-repo/dotfiles"
chezmoi add ~/.bashrc ~/.config/Code/User/settings.json   # add what you want synced
```

On PC 2, after cloning the repo:

```sh
make backup-init
chezmoi init --source="$PWD/.backup-repo/dotfiles"
chezmoi diff      # see what would change
chezmoi apply     # apply it (make apply does this for you)
```

Rules:

- If `REPO_DIR` is set in `.env`, substitute its path for `.backup-repo`.
- **Never add caches**: no `~/.cache`, no browser profiles, no
  `~/.config/Code/CachedData` style folders. Add config files deliberately,
  one by one — never `chezmoi add ~/.config` wholesale.
- **Secrets only encrypted**: use chezmoi's age or GPG encryption for
  anything secret. Never commit plain-text SSH/GPG private keys.
  Each PC should have its own SSH key anyway.
- `make sync` runs `chezmoi re-add` (refresh already-managed files from
  this PC) on export and `chezmoi apply` on apply. Adding *new* files
  stays a deliberate manual step.
- Exports record managed file and directory modes separately from Git.
  Apply assigns them to `BACKUP_OWNER` (or the current service user) and
  that user's primary group. The service user still needs access to them.
