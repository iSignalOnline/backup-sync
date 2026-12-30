#!/usr/bin/env python3
"""Print aggregate statistics for a backup checkout without reading file contents."""
import argparse
import datetime
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path


def fail_walk(error):
    raise error


def totals(root, exclude=None):
    files = directories = symlinks = size = 0
    for folder, dirs, names in os.walk(root, followlinks=False, onerror=fail_walk):
        for name in dirs + names:
            path = Path(folder) / name
            if path == exclude:
                continue
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                symlinks += 1
            elif stat.S_ISDIR(info.st_mode):
                directories += 1
            elif stat.S_ISREG(info.st_mode):
                files += 1
                size += info.st_size
            else:
                raise ValueError(f"unsupported filesystem entry in backup: {path}")
    return files, directories, symlinks, size


def managed_targets(repo):
    source = repo / "dotfiles"
    if source.is_symlink():
        raise ValueError("dotfiles source must not be a symlink")
    if not source.exists():
        return "0"
    if not source.is_dir():
        raise ValueError("dotfiles source is not a directory")
    if not shutil.which("chezmoi"):
        print("WARNING: chezmoi unavailable; managed target count is unknown", file=sys.stderr)
        return "null"
    result = subprocess.run(
        ["chezmoi", f"--source={source}", "managed", "--include=files,dirs,symlinks",
         "--path-style=relative", "-0"],
        stdout=subprocess.PIPE, check=True,
    )
    if result.stdout and not result.stdout.endswith(b"\0"):
        raise ValueError("invalid chezmoi managed target list")
    return str(result.stdout.count(b"\0"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", required=True, type=Path)
    args = parser.parse_args()
    repo = args.repo.resolve(strict=True)
    if not repo.is_dir():
        raise ValueError("backup checkout is not a directory")
    files, dirs, links, size = totals(repo, exclude=repo / "state.yml")
    git_dir = repo / ".git"
    if git_dir.is_symlink():
        raise ValueError("Git metadata directory must not be a symlink")
    private = git_dir / "rocky-sync-private"
    if private.is_symlink():
        raise ValueError("private backup folder must not be a symlink")
    if private.exists():
        if not private.is_dir():
            raise ValueError("private backup folder is not a directory")
        private_files, private_dirs, private_links, private_size = totals(private)
    else:
        private_files = private_dirs = private_links = private_size = 0
    machines = repo / "config" / "machines"
    if (repo / "config").is_symlink() or machines.is_symlink():
        raise ValueError("machine configuration directory must not be a symlink")
    machine_count = sum(1 for path in machines.glob("*.yaml")
                        if path.is_file() and not path.is_symlink()) if machines.exists() else 0
    managed = managed_targets(repo)
    generated = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
    print(f'generated_at_utc: "{generated}"')
    print(f"registered_machines: {machine_count}")
    print(f"chezmoi_targets: {managed}")
    print(f"files: {files}")
    print(f"directories: {dirs}")
    print(f"symlinks: {links}")
    print(f"size_bytes: {size}")
    print(f"size_mb: {size / 1_000_000:.6f}")
    print(f"size_gb: {size / 1_000_000_000:.9f}")
    print(f"private_files: {private_files}")
    print(f"private_directories: {private_dirs}")
    print(f"private_symlinks: {private_links}")
    print(f"private_size_bytes: {private_size}")
    print(f"private_size_mb: {private_size / 1_000_000:.6f}")
    print(f"private_size_gb: {private_size / 1_000_000_000:.9f}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"backup state: {error}", file=sys.stderr)
        sys.exit(1)
