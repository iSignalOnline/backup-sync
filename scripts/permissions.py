#!/usr/bin/env python3
"""Capture file metadata and resolve it for restore."""

import argparse
import grp
import json
import os
import pwd
import stat
import subprocess
import sys
from pathlib import Path


def account(uid):
    try:
        return pwd.getpwuid(uid).pw_name
    except KeyError:
        raise ValueError(f"no user name for uid {uid}") from None


def group(gid):
    try:
        return grp.getgrgid(gid).gr_name
    except KeyError:
        raise ValueError(f"no group name for gid {gid}") from None


def target_account(name):
    try:
        user = pwd.getpwnam(name)
    except KeyError:
        raise ValueError(f"target user does not exist: {name}") from None
    group(user.pw_gid)
    return user


def read_manifest(path):
    with open(path, encoding="utf-8") as file:
        data = json.load(file)
    if not isinstance(data, dict):
        raise ValueError(f"invalid permissions manifest: {path}")
    return data


def entry(data, key):
    if key not in data:
        raise ValueError(f"permissions missing for {key}; export again on the source")
    item = data[key]
    if not isinstance(item, dict):
        raise ValueError(f"invalid permissions for {key}")
    mode = item.get("mode")
    if not isinstance(mode, str) or len(mode) != 4 or any(c not in "01234567" for c in mode):
        raise ValueError(f"invalid mode for {key}")
    if item.get("type") not in ("file", "directory", "symlink") or not isinstance(item.get("owner"), str):
        raise ValueError(f"invalid permissions for {key}")
    return item


def capture():
    fields = sys.stdin.buffer.read().split(b"\0")
    if fields[-1] != b"" or len(fields) % 2 != 1:
        raise ValueError("invalid path list")
    result = {}
    for i in range(0, len(fields) - 1, 2):
        key, path = (os.fsdecode(fields[i]), os.fsdecode(fields[i + 1]))
        info = os.lstat(path)
        if stat.S_ISREG(info.st_mode):
            kind = "file"
        elif stat.S_ISDIR(info.st_mode):
            kind = "directory"
        elif stat.S_ISLNK(info.st_mode):
            kind = "symlink"
        else:
            raise ValueError(f"unsupported file type: {path}")
        result[key] = {
            "mode": f"{stat.S_IMODE(info.st_mode):04o}",
            "owner": account(info.st_uid),
            "group": group(info.st_gid),
            "type": kind,
        }
    json.dump(result, sys.stdout, indent=2, sort_keys=True)
    print()


def load_if_needed(path, needed):
    if not needed:
        return {}
    if not os.path.isfile(path):
        raise ValueError(f"permissions manifest missing: {path}; export again on the source")
    return read_manifest(path)


def system_permissions(config_path, state):
    with open(config_path, encoding="utf-8") as file:
        config = json.load(file)
    sync = config.get("sync", {})
    etc_paths = config.get("etc_allowlist", []) if sync.get("etc_files", True) else []
    zone_dir = Path(state) / "system" / "firewalld-zones"
    zone_payloads = sorted(p.name for p in zone_dir.glob("*.xml")) if sync.get("firewalld", True) else []
    system = Path(state) / "system"
    etc_manifest = load_if_needed(system / "etc-permissions.json", bool(etc_paths))
    zone_path = system / "firewalld-permissions.json"
    if sync.get("firewalld", True) and zone_path.is_file():
        zone_manifest = read_manifest(zone_path)
    else:
        zone_manifest = load_if_needed(zone_path, bool(zone_payloads))
    zones = sorted(zone_manifest)
    result = {"etc": {}, "zones": {}}
    for kind, keys, manifest in (
        ("etc", etc_paths, etc_manifest),
        ("zones", zones, zone_manifest),
    ):
        for key in keys:
            if not isinstance(key, str):
                raise ValueError(f"invalid {kind} path")
            if kind == "etc":
                if not key.startswith("/etc/") or os.path.normpath(key) != key:
                    raise ValueError(f"invalid /etc allowlist path: {key}")
                if (key in ("/etc/fstab", "/etc/hostname", "/etc/machine-id", "/etc/resolv.conf")
                        or key.startswith(("/etc/ssh/ssh_host_", "/etc/NetworkManager/"))):
                    raise ValueError(f"refusing per-machine file: {key}")
                if os.path.realpath(key) != key:
                    raise ValueError(f"symlink in /etc target path: {key}")
                payload = system / "etc" / key.removeprefix("/etc/")
            else:
                if os.path.basename(key) != key or not key.endswith(".xml"):
                    raise ValueError(f"invalid firewalld zone name: {key}")
                destination = f"/etc/firewalld/zones/{key}"
                if os.path.realpath(destination) != destination:
                    raise ValueError(f"symlink in firewalld target path: {destination}")
                payload = zone_dir / key
            if os.path.commonpath((os.path.realpath(system), os.path.realpath(payload))) != os.path.realpath(system):
                raise ValueError(f"backup file escapes system state: {payload}")
            if not payload.is_file() or payload.is_symlink():
                raise ValueError(f"missing or invalid backup file: {payload}")
            metadata = entry(manifest, key)
            if metadata["type"] != "file":
                raise ValueError(f"expected regular file permissions for {key}")
            owner = target_account(metadata["owner"])
            result[kind][key] = {
                "mode": metadata["mode"],
                "owner": str(owner.pw_uid),
                "group": str(owner.pw_gid),
            }
    json.dump({"backup_permissions": result}, sys.stdout)
    print()


def override_paths(directory, manifest_path):
    directory = Path(directory)
    existing = list(directory.iterdir())
    if os.path.isfile(manifest_path):
        manifest = read_manifest(manifest_path)
    else:
        manifest = load_if_needed(manifest_path, bool(existing))
    for key in sorted(manifest):
        if not isinstance(key, str) or os.path.basename(key) != key or key in ("", ".", ".."):
            raise ValueError(f"invalid Flatpak override name: {key}")
        payload = directory / key
        if not payload.is_file() or payload.is_symlink() or entry(manifest, key)["type"] != "file":
            raise ValueError(f"missing or invalid Flatpak override: {payload}")
        sys.stdout.buffer.write(os.fsencode(key) + b"\0")


def validate_relative(relative):
    if (os.path.isabs(relative) or relative in ("", ".", "..")
            or os.path.normpath(relative) != relative or relative.startswith("../")):
        raise ValueError(f"invalid managed path: {relative}")


def record_chezmoi_modes(source, base, paths_path, manifest_path):
    with open(paths_path, "rb") as file:
        raw = file.read()
    if raw and not raw.endswith(b"\0"):
        raise ValueError("invalid managed path list")
    paths = [os.fsdecode(p) for p in raw.split(b"\0") if p]
    manifest = load_if_needed(manifest_path, bool(paths))
    command = ["chezmoi", f"--source={source}", "state"]
    result = subprocess.run(command + ["dump"], check=True, stdout=subprocess.PIPE, text=True)
    state = json.loads(result.stdout).get("entryState")
    if not isinstance(state, dict):
        raise ValueError("invalid chezmoi entry state")
    for relative in paths:
        validate_relative(relative)
        metadata = entry(manifest, relative)
        if metadata["type"] == "symlink":
            continue
        path = os.path.abspath(os.path.join(base, relative))
        existing = state.get(path)
        if existing is None:
            continue
        expected_type = "dir" if metadata["type"] == "directory" else "file"
        if not isinstance(existing, dict) or existing.get("type") != expected_type or not isinstance(existing.get("mode"), int):
            raise ValueError(f"invalid chezmoi state for {path}")
        mode = int(metadata["mode"], 8) & 0o777
        if stat.S_IMODE(os.lstat(path).st_mode) & 0o777 != mode:
            raise ValueError(f"mode changed while recording chezmoi state: {path}")
        # Acknowledge only our mode change; preserve chezmoi's content digest and type bits.
        updated = (existing["mode"] & ~0o777) | mode
        if updated != existing["mode"]:
            existing["mode"] = updated
            subprocess.run(command + [
                "set", "--bucket=entryState", f"--key={path}", f"--value={json.dumps(existing)}",
            ], check=True)


def user_permissions(manifest_path, base, paths_path, user_name, action):
    with open(paths_path, "rb") as file:
        raw = file.read()
    if raw and not raw.endswith(b"\0"):
        raise ValueError("invalid managed path list")
    paths = [os.fsdecode(p) for p in raw.split(b"\0") if p]
    manifest = load_if_needed(manifest_path, bool(paths))
    user = target_account(user_name)
    root = os.path.abspath(base)
    entries = []
    for relative in paths:
        validate_relative(relative)
        metadata = entry(manifest, relative)
        path = os.path.join(root, relative)
        parent = os.path.dirname(path)
        if os.path.commonpath((root, os.path.realpath(parent))) != root:
            raise ValueError(f"managed path escapes target directory: {relative}")
        entries.append((relative, path, metadata))
        if action == "check":
            print(f"{path}: {metadata['mode']} {user.pw_name}:{group(user.pw_gid)}")
    if action == "check":
        return
    if action == "needs-privilege":
        needs_root = False
        for _, path, metadata in entries:
            try:
                info = os.lstat(path)
            except PermissionError:
                needs_root = True
                continue
            unchanged = (info.st_uid == user.pw_uid and info.st_gid == user.pw_gid
                         and (metadata["type"] == "symlink"
                              or stat.S_IMODE(info.st_mode) == int(metadata["mode"], 8)))
            if not unchanged and (info.st_uid != os.geteuid() or user.pw_uid != os.geteuid()
                                  or user.pw_gid not in (os.getgroups() + [os.getegid()])):
                needs_root = True
        print("yes" if needs_root and os.geteuid() != 0 else "no")
        return
    expected = {"file": stat.S_ISREG, "directory": stat.S_ISDIR, "symlink": stat.S_ISLNK}
    for relative, path, metadata in sorted(entries, key=lambda e: e[0].count("/"), reverse=True):
        parts = relative.split("/")
        directory_fd = os.open(root, os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            for component in parts[:-1]:
                next_fd = os.open(component, os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory_fd)
                os.close(directory_fd)
                directory_fd = next_fd
            file_fd = os.open(parts[-1], os.O_PATH | os.O_NOFOLLOW, dir_fd=directory_fd)
            try:
                info = os.fstat(file_fd)
                if not expected[metadata["type"]](info.st_mode):
                    raise ValueError(f"file type changed for {path}")
                change_owner = info.st_uid != user.pw_uid or info.st_gid != user.pw_gid
                if metadata["type"] == "symlink":
                    if change_owner:
                        os.chown(parts[-1], user.pw_uid, user.pw_gid, dir_fd=directory_fd, follow_symlinks=False)
                else:
                    fd_path = f"/proc/self/fd/{file_fd}"
                    if change_owner:
                        os.chown(fd_path, user.pw_uid, user.pw_gid)
                    if change_owner or stat.S_IMODE(info.st_mode) != int(metadata["mode"], 8):
                        os.chmod(fd_path, int(metadata["mode"], 8))
            finally:
                os.close(file_fd)
        finally:
            os.close(directory_fd)


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("capture")
    system = commands.add_parser("system")
    system.add_argument("config")
    system.add_argument("state")
    overrides = commands.add_parser("override-paths")
    overrides.add_argument("directory")
    overrides.add_argument("manifest")
    chezmoi = commands.add_parser("record-chezmoi")
    chezmoi.add_argument("source")
    chezmoi.add_argument("base")
    chezmoi.add_argument("paths")
    chezmoi.add_argument("manifest")
    user = commands.add_parser("user")
    user.add_argument("manifest")
    user.add_argument("base")
    user.add_argument("paths")
    user.add_argument("owner")
    user.add_argument("--action", choices=["check", "needs-privilege", "apply"], default="apply")
    args = parser.parse_args()
    if args.command == "capture":
        capture()
    elif args.command == "system":
        system_permissions(args.config, args.state)
    elif args.command == "override-paths":
        override_paths(args.directory, args.manifest)
    elif args.command == "record-chezmoi":
        record_chezmoi_modes(args.source, args.base, args.paths, args.manifest)
    else:
        user_permissions(args.manifest, args.base, args.paths, args.owner, args.action)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"permissions: {error}", file=sys.stderr)
        sys.exit(1)
