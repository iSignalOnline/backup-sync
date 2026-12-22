# state/ — exported lists

Generated in the private backup checkout's `state/` directory by
`make export` / `make sync`. Plain-text lists only:

- `dnf/` — manually-installed packages, groups, enabled repos/COPRs,
  third-party `.repo` reference copies, local-RPM manifest
- `flatpak/` — remotes, apps (scope + origin), per-app overrides
- `vscode/` — extension IDs
- `extras/` — pipx / uv / npm / pnpm / cargo lists, plus the Snap list
  when enabled and installed (not automatically replayed)
- `system/` — systemd units, firewalld, SELinux local changes,
  sysctl.d, tuned, cron, fonts/themes, allowlisted /etc files
- `gnome/` — pruned `dconf dump`

These files are the sync payload: commit them, and the other PC
replays them. Edit config in `config/`, not these generated files
(your edits would be overwritten on the next export).
