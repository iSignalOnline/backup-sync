#!/usr/bin/env python3
"""Focused tests for permissions export and restore."""

import json
import os
import pwd
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("permissions.py")


class PermissionsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.owner = pwd.getpwuid(os.getuid())
        self.manifest = self.root / "permissions.json"
        self.paths = self.root / "paths"

    def run_script(self, *args, data=None, success=True):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), *map(str, args)],
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        self.assertEqual(result.returncode == 0, success, result.stderr.decode())
        return result

    def capture(self, pairs):
        data = b"".join(os.fsencode(key) + b"\0" + os.fsencode(path) + b"\0" for key, path in pairs)
        result = self.run_script("capture", data=data)
        self.manifest.write_bytes(result.stdout)
        return json.loads(result.stdout)

    def test_user_file_modes_and_owner(self):
        source = self.root / "source"
        target = self.root / "target"
        source.mkdir()
        target.mkdir()
        (source / "config").write_text("source")
        (target / "config").write_text("target")
        (source / "config").chmod(0o751)
        (target / "config").chmod(0o600)
        metadata = self.capture([("config", source / "config")])
        self.assertEqual(metadata["config"]["mode"], "0751")
        self.assertEqual(metadata["config"]["owner"], self.owner.pw_name)
        metadata["config"]["owner"] = "source-user-not-on-target"
        self.manifest.write_text(json.dumps(metadata))
        self.paths.write_bytes(b"config\0")

        self.run_script("user", self.manifest, target, self.paths, self.owner.pw_name, "--action", "check")
        self.assertEqual(stat.S_IMODE((target / "config").stat().st_mode), 0o600)
        root = pwd.getpwnam("root")
        preview = self.run_script("user", self.manifest, target, self.paths, root.pw_name, "--action", "check")
        self.assertIn(b"root:", preview.stdout)
        self.assertEqual(stat.S_IMODE((target / "config").stat().st_mode), 0o600)
        self.run_script("user", self.manifest, target, self.paths, self.owner.pw_name)
        info = (target / "config").stat()
        self.assertEqual(stat.S_IMODE(info.st_mode), 0o751)
        self.assertEqual((info.st_uid, info.st_gid), (self.owner.pw_uid, self.owner.pw_gid))
        self.run_script("user", self.manifest, target, self.paths, self.owner.pw_name)
        self.assertEqual((target / "config").stat().st_ctime_ns, info.st_ctime_ns)

    def test_symlinks_are_not_followed_and_escaping_parents_are_rejected(self):
        source = self.root / "source"
        target = self.root / "target"
        outside = self.root / "outside"
        source.mkdir()
        target.mkdir()
        outside.mkdir()
        (outside / "file").write_text("outside")
        (outside / "file").chmod(0o600)
        (source / "link").symlink_to(outside / "file")
        (target / "link").symlink_to(outside / "file")
        self.capture([("link", source / "link")])
        self.paths.write_bytes(b"link\0")
        self.run_script("user", self.manifest, target, self.paths, self.owner.pw_name)
        self.assertEqual(stat.S_IMODE((outside / "file").stat().st_mode), 0o600)

        (target / "escape").symlink_to(outside, target_is_directory=True)
        self.paths.write_bytes(b"escape/file\0")
        self.manifest.write_text(json.dumps({"escape/file": {
            "mode": "0755", "owner": self.owner.pw_name, "type": "file",
        }}))
        result = self.run_script("user", self.manifest, target, self.paths, self.owner.pw_name, success=False)
        self.assertIn(b"escapes target directory", result.stderr)

    def test_system_owner_and_primary_group_are_resolved(self):
        system = self.root / "state" / "system"
        (system / "etc").mkdir(parents=True)
        payload = system / "etc" / "permission-test.conf"
        payload.write_text("data")
        payload.chmod(0o640)
        self.capture([("/etc/permission-test.conf", payload)])
        (system / "etc-permissions.json").write_bytes(self.manifest.read_bytes())
        config = self.root / "config.json"
        config.write_text(json.dumps({
            "sync": {"etc_files": True, "firewalld": False},
            "etc_allowlist": ["/etc/permission-test.conf"],
        }))
        result = self.run_script("system", config, self.root / "state")
        metadata = json.loads(result.stdout)["backup_permissions"]["etc"]["/etc/permission-test.conf"]
        self.assertEqual(metadata, {
            "mode": "0640", "owner": str(self.owner.pw_uid), "group": str(self.owner.pw_gid),
        })

        data = json.loads(self.manifest.read_text())
        data["/etc/permission-test.conf"]["owner"] = "missing-permissions-test-user"
        (system / "etc-permissions.json").write_text(json.dumps(data))
        result = self.run_script("system", config, self.root / "state", success=False)
        self.assertIn(b"target user does not exist", result.stderr)

    def test_missing_metadata_and_unknown_target_fail(self):
        target = self.root / "target"
        target.mkdir()
        self.paths.write_bytes(b"file\0")
        result = self.run_script("user", self.manifest, target, self.paths, self.owner.pw_name, success=False)
        self.assertIn(b"permissions manifest missing", result.stderr)
        self.manifest.write_text("{}")
        result = self.run_script("user", self.manifest, target, self.paths, "missing-permissions-test-user", success=False)
        self.assertIn(b"target user does not exist", result.stderr)
        result = self.run_script("user", self.manifest, target, self.paths, self.owner.pw_name, success=False)
        self.assertIn(b"permissions missing", result.stderr)

    def test_only_current_override_and_zone_manifest_entries_are_restored(self):
        state = self.root / "state"
        zones = state / "system" / "firewalld-zones"
        overrides = state / "flatpak" / "overrides"
        zones.mkdir(parents=True)
        overrides.mkdir(parents=True)
        for directory in (zones, overrides):
            (directory / "current.xml").write_text("current")
            (directory / "old.xml").write_text("old")
        self.capture([("current.xml", zones / "current.xml")])
        (state / "system" / "firewalld-permissions.json").write_bytes(self.manifest.read_bytes())
        config = self.root / "config.json"
        config.write_text(json.dumps({"sync": {"etc_files": False, "firewalld": True}}))
        result = self.run_script("system", config, state)
        self.assertEqual(list(json.loads(result.stdout)["backup_permissions"]["zones"]), ["current.xml"])

        self.capture([("current.xml", overrides / "current.xml")])
        result = self.run_script("override-paths", overrides, self.manifest)
        self.assertEqual(result.stdout, b"current.xml\0")

    @unittest.skipUnless(shutil.which("chezmoi") and shutil.which("git"), "chezmoi and git are required")
    def test_export_and_apply_user_files(self):
        project = self.root / "project"
        backup = self.root / "backup"
        source_home = self.root / "source-home"
        target_home = self.root / "target-home"
        bin_dir = self.root / "bin"
        for path in (project / "scripts", project / "config", backup, source_home, target_home, bin_dir):
            path.mkdir(parents=True)
        project_scripts = SCRIPT.parent
        for name in ("permissions.py", "config.py", "lib.sh", "apply.sh", "export-gnome.sh", "export-flatpak.sh"):
            shutil.copy2(project_scripts / name, project / "scripts" / name)
        shutil.copy2(project_scripts.parent / "config" / "common.yaml", project / "config" / "common.yaml")
        (project / "config" / "dotfiles.yaml").write_text("files: []\n")
        (project / ".env").write_text(f"BACKUP_OWNER={self.owner.pw_name}\n")
        subprocess.run(["git", "init", "-q", str(backup)], check=True)
        identity = subprocess.check_output([
            "bash", "-c", f'source "{project}/scripts/lib.sh"; machine_hash',
        ], text=True).strip()
        machine = backup / "config" / "machines"
        machine.mkdir(parents=True)
        (machine / f"{identity}.yaml").write_text(
            "role: both\nsync:\n  dnf: false\n  flatpak: true\n"
            "  dotfiles: true\n  gnome_settings: false\n  system_services: false\n"
            "  firewalld: false\n  selinux: false\n  etc_files: false\n"
            "  vscode_extensions: false\n"
        )
        for name in ("flatpak", "ansible-playbook"):
            executable = bin_dir / name
            executable.write_text("#!/bin/sh\nexit 0\n")
            executable.chmod(0o755)
        source_file = source_home / ".config" / "example"
        source_file.parent.mkdir()
        source_file.write_text("dotfile\n")
        source_file.chmod(0o640)
        override = source_home / ".local" / "share" / "flatpak" / "overrides" / "org.example.App"
        override.parent.mkdir(parents=True)
        override.write_text("override\n")
        override.chmod(0o600)
        environment = os.environ.copy()
        environment.update({
            "HOME": str(source_home), "REPO_DIR": str(backup), "PATH": f"{bin_dir}:{environment['PATH']}",
            "DRY_RUN": "0", "YES": "1", "XDG_CONFIG_HOME": str(source_home / ".config"),
            "XDG_CACHE_HOME": str(source_home / ".cache"),
        })
        environment.pop("BACKUP_OWNER", None)
        subprocess.run([
            "chezmoi", f"--source={backup / 'dotfiles'}", "add", str(source_file),
        ], env=environment, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        for name in ("export-gnome.sh", "export-flatpak.sh"):
            subprocess.run([str(project / "scripts" / name)], env=environment, check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        environment.update({
            "HOME": str(target_home), "XDG_CONFIG_HOME": str(target_home / ".config"),
            "XDG_CACHE_HOME": str(target_home / ".cache"),
        })
        environment["BACKUP_OWNER"] = "missing-permissions-test-user"
        failed = subprocess.run([str(project / "scripts" / "apply.sh")], env=environment,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn(b"target user does not exist", failed.stderr)
        environment.pop("BACKUP_OWNER")
        for _ in range(2):
            applied = subprocess.run([str(project / "scripts" / "apply.sh")], env=environment, check=False,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(applied.returncode, 0, (applied.stdout + applied.stderr).decode())
        restored = target_home / ".config" / "example"
        restored_override = target_home / ".local" / "share" / "flatpak" / "overrides" / "org.example.App"
        self.assertEqual(restored.read_text(), "dotfile\n")
        self.assertEqual(stat.S_IMODE(restored.stat().st_mode), 0o640)
        self.assertEqual(restored_override.read_text(), "override\n")
        self.assertEqual(stat.S_IMODE(restored_override.stat().st_mode), 0o600)
        self.assertEqual(restored.stat().st_gid, self.owner.pw_gid)
        restored.write_text("local edit\n")
        failed = subprocess.run([str(project / "scripts" / "apply.sh")], env=environment,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        self.assertNotEqual(failed.returncode, 0)
        self.assertEqual(restored.read_text(), "local edit\n")


if __name__ == "__main__":
    unittest.main()
