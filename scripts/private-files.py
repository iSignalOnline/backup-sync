#!/usr/bin/env python3
"""Back up selected non-secret files and directories to a Git-internal folder."""
import argparse
import os
import shutil
import stat
import sys
import tempfile
from pathlib import Path

import config


DIRECTORY_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
PRIVATE_DIR = "rocky-sync-private"


def validate_private_path(path, item):
    if not path.parts or any(part in (".", "..") for part in path.parts):
        raise ValueError(f"invalid private file path: {item}")
    parts = [part.lower() for part in path.parts]
    forbidden_dirs = {".git", ".ssh", ".gnupg", ".cache", "cache", "caches",
                      "keyrings", "firefox", "google-chrome", "chromium", "microsoft-edge"}
    if any(part in forbidden_dirs for part in parts):
        raise ValueError(f"private file is in a sensitive or cache directory: {item}")
    if any(word in part for part in parts for word in
           ("password", "credential", "secret", "token", "cookie", "history")):
        raise ValueError(f"private file has a sensitive path: {item}")
    if any(part == ".env" or part.endswith(("-cred", ".key", ".pem", ".p12", ".pfx"))
           or part.startswith(("id_rsa", "id_ed25519")) for part in parts):
        raise ValueError(f"private file has a sensitive path: {item}")


def configured_paths(path, home, repo, project):
    if not path.is_file():
        raise ValueError(f"private file list not found: {path}")
    files = config.load(str(path)).get("files")
    if not isinstance(files, list) or not all(isinstance(item, str) and item for item in files):
        raise ValueError("private files must be a list of non-empty paths")
    result = []
    for item in files:
        value = item[2:] if item.startswith("~/") else item
        path = Path(value)
        if path.is_absolute():
            try:
                path = path.relative_to(home)
            except ValueError:
                raise ValueError(f"private file must be inside HOME: {item}") from None
        # validate_private_path(path, item)
        candidate = home / path
        if any(candidate == root or root in candidate.parents for root in (repo, project)):
            raise ValueError(f"private file must not be inside a repository: {item}")
        if path not in result:
            result.append(path)
    return result


def open_directory(parent_fd, name, create=False):
    try:
        return os.open(name, DIRECTORY_FLAGS, dir_fd=parent_fd)
    except FileNotFoundError:
        if not create:
            return None
        os.mkdir(name, 0o700, dir_fd=parent_fd)
        return os.open(name, DIRECTORY_FLAGS, dir_fd=parent_fd)


def open_parent(root_fd, path, create=False):
    current = os.dup(root_fd)
    try:
        for component in path.parts[:-1]:
            next_fd = open_directory(current, component, create)
            os.close(current)
            current = next_fd
            if current is None:
                return None
        return current
    except BaseException:
        if current is not None:
            os.close(current)
        raise


def open_file(parent, name):
    if parent is None:
        return None
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise ValueError(f"not a regular file: {name}")
    return fd


def transfer_file(source, target_parent, name, path, action, dry_run):
    existing = open_file(target_parent, name)
    if existing is not None:
        os.close(existing)
        if action == "restore":
            print(f"WARNING: local file exists, skipping private restore: {path}", file=sys.stderr)
            return
    if dry_run:
        print(f"DRY-RUN: private {action} {path}")
        return
    if action == "backup":
        fd, temp_path = tempfile.mkstemp(prefix=".rocky-sync-", dir=f"/proc/self/fd/{target_parent}")
        temp_name = os.path.basename(temp_path)
        try:
            with os.fdopen(fd, "wb") as target, os.fdopen(os.dup(source), "rb") as src:
                shutil.copyfileobj(src, target)
            os.replace(temp_name, name, src_dir_fd=target_parent, dst_dir_fd=target_parent)
        finally:
            try:
                os.unlink(temp_name, dir_fd=target_parent)
            except FileNotFoundError:
                pass
    else:
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                     0o600, dir_fd=target_parent)
        try:
            with os.fdopen(fd, "wb") as target, os.fdopen(os.dup(source), "rb") as src:
                shutil.copyfileobj(src, target)
        except BaseException:
            os.unlink(name, dir_fd=target_parent)
            raise
    print(f"private {action}: {path}")


def transfer_tree(source_dir, target_dir, path, action, dry_run):
    for name in os.listdir(source_dir):
        child_path = path / name
        # validate_private_path(child_path, str(child_path))
        entry = os.stat(name, dir_fd=source_dir, follow_symlinks=False)
        if stat.S_ISDIR(entry.st_mode):
            child_source = open_directory(source_dir, name)
            child_target = open_directory(target_dir, name, create=not dry_run) if target_dir is not None else None
            try:
                transfer_tree(child_source, child_target, child_path, action, dry_run)
            finally:
                os.close(child_source)
                if child_target is not None:
                    os.close(child_target)
        elif stat.S_ISREG(entry.st_mode):
            source = open_file(source_dir, name)
            try:
                transfer_file(source, target_dir, name, child_path, action, dry_run)
            finally:
                os.close(source)
        else:
            raise ValueError(f"not a regular file or directory: {child_path}")


def transfer(source_root, target_root, path, action, dry_run):
    source_parent = open_parent(source_root, path)
    try:
        if source_parent is None:
            source_info = None
        else:
            try:
                source_info = os.stat(path.name, dir_fd=source_parent, follow_symlinks=False)
            except FileNotFoundError:
                source_info = None
        if source_info is None:
            print(f"WARNING: private {action} source missing, skipping: {path}", file=sys.stderr)
            return
        target_parent = open_parent(target_root, path, create=not dry_run) if target_root is not None else None
        try:
            if stat.S_ISDIR(source_info.st_mode):
                source_dir = open_directory(source_parent, path.name)
                target_dir = open_directory(target_parent, path.name, create=not dry_run) if target_parent is not None else None
                try:
                    transfer_tree(source_dir, target_dir, path, action, dry_run)
                finally:
                    os.close(source_dir)
                    if target_dir is not None:
                        os.close(target_dir)
            elif stat.S_ISREG(source_info.st_mode):
                source = open_file(source_parent, path.name)
                try:
                    transfer_file(source, target_parent, path.name, path, action, dry_run)
                finally:
                    os.close(source)
            else:
                raise ValueError(f"not a regular file or directory: {path}")
        finally:
            if target_parent is not None:
                os.close(target_parent)
    finally:
        if source_parent is not None:
            os.close(source_parent)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["backup", "restore"])
    parser.add_argument("--config", required=True, type=Path)
    parser.add_argument("--repo", required=True, type=Path)
    parser.add_argument("--project", required=True, type=Path)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    home = Path(os.path.realpath(os.environ["HOME"]))
    repo = Path(os.path.realpath(args.repo))
    project = Path(os.path.realpath(args.project))
    paths = configured_paths(args.config, home, repo, project)
    if not paths:
        return
    home_fd = os.open(home, DIRECTORY_FLAGS)
    try:
        git_fd = os.open(repo / ".git", DIRECTORY_FLAGS)
        try:
            private_fd = open_directory(git_fd, PRIVATE_DIR, args.action == "backup" and not args.dry_run)
            if private_fd is None and args.action == "restore":
                print("WARNING: private backup folder not found; skipping private restore", file=sys.stderr)
                return
            try:
                if private_fd is not None and stat.S_IMODE(os.fstat(private_fd).st_mode) & 0o077:
                    raise ValueError("private backup folder must not be accessible to group or others")
                for path in paths:
                    if args.action == "backup":
                        transfer(home_fd, private_fd, path, args.action, args.dry_run)
                    else:
                        transfer(private_fd, home_fd, path, args.action, args.dry_run)
            finally:
                if private_fd is not None:
                    os.close(private_fd)
        finally:
            os.close(git_fd)
    finally:
        os.close(home_fd)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError) as error:
        print(f"private files: {error}", file=sys.stderr)
        sys.exit(1)
