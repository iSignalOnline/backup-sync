#!/usr/bin/env python3
"""Back up selected files and directories to a Git-internal folder."""
import argparse
import os
import shutil
import stat
import sys
import tempfile
from pathlib import Path

import config


DIRECTORY_FLAGS = os.O_RDONLY | os.O_DIRECTORY
PRIVATE_DIR = "rocky-sync-private"


def configured_paths(path, home):
    if not path.is_file():
        raise ValueError(f"private file list not found: {path}")
    files = config.load(str(path)).get("files")
    if not isinstance(files, list) or not all(isinstance(item, str) and item for item in files):
        raise ValueError("private files must be a list of non-empty paths")
    result = []
    for item in files:
        expanded = Path(os.path.expanduser(item))
        if not expanded.is_absolute():
            expanded = home / expanded
        try:
            rel = expanded.relative_to(home)
            entry = (False, rel, rel)
        except ValueError:
            rel = expanded.relative_to("/")
            entry = (True, rel, Path("_abs") / rel)
        if entry not in result:
            result.append(entry)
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
        fd = os.open(name, os.O_RDONLY | os.O_NONBLOCK, dir_fd=parent)
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        return None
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
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL,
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
        try:
            entry = os.stat(name, dir_fd=source_dir, follow_symlinks=True)
        except FileNotFoundError:
            print(f"WARNING: broken symlink, skipping: {child_path}", file=sys.stderr)
            continue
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
            if source is None:
                continue
            try:
                transfer_file(source, target_dir, name, child_path, action, dry_run)
            finally:
                os.close(source)
        else:
            print(f"WARNING: skipping special file: {child_path}", file=sys.stderr)


def transfer(source_root, target_root, source_path, target_path, action, dry_run):
    source_parent = open_parent(source_root, source_path)
    try:
        if source_parent is None:
            source_info = None
        else:
            try:
                source_info = os.stat(source_path.name, dir_fd=source_parent, follow_symlinks=True)
            except FileNotFoundError:
                source_info = None
        if source_info is None:
            print(f"WARNING: private {action} source missing, skipping: {source_path}", file=sys.stderr)
            return
        target_parent = open_parent(target_root, target_path, create=not dry_run) if target_root is not None else None
        try:
            if stat.S_ISDIR(source_info.st_mode):
                source_dir = open_directory(source_parent, source_path.name)
                target_dir = open_directory(target_parent, target_path.name, create=not dry_run) if target_parent is not None else None
                try:
                    transfer_tree(source_dir, target_dir, source_path, action, dry_run)
                finally:
                    os.close(source_dir)
                    if target_dir is not None:
                        os.close(target_dir)
            elif stat.S_ISREG(source_info.st_mode):
                source = open_file(source_parent, source_path.name)
                if source is None:
                    return
                try:
                    transfer_file(source, target_parent, target_path.name, source_path, action, dry_run)
                finally:
                    os.close(source)
            else:
                print(f"WARNING: skipping special file: {source_path}", file=sys.stderr)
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
    paths = configured_paths(args.config, home)
    if not paths:
        return
    home_fd = os.open(home, DIRECTORY_FLAGS)
    root_fd = os.open("/", DIRECTORY_FLAGS)
    try:
        git_fd = os.open(repo / ".git", DIRECTORY_FLAGS)
        try:
            private_fd = open_directory(git_fd, PRIVATE_DIR, args.action == "backup" and not args.dry_run)
            if private_fd is None and args.action == "restore":
                print("WARNING: private backup folder not found; skipping private restore", file=sys.stderr)
                return
            try:
                for is_abs, local_path, backup_path in paths:
                    local_root = root_fd if is_abs else home_fd
                    if args.action == "backup":
                        transfer(local_root, private_fd, local_path, backup_path, args.action, args.dry_run)
                    else:
                        transfer(private_fd, local_root, backup_path, local_path, args.action, args.dry_run)
            finally:
                if private_fd is not None:
                    os.close(private_fd)
        finally:
            os.close(git_fd)
    finally:
        os.close(root_fd)
        os.close(home_fd)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError) as error:
        print(f"private files: {error}", file=sys.stderr)
        sys.exit(1)
