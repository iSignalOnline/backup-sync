#!/usr/bin/env python3
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("private-files.py")


class PrivateFilesTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.repo = self.root / "backup"
        self.home = self.root / "home"
        self.project = self.root / "project"
        for path in (self.repo, self.home, self.project):
            path.mkdir()
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        self.config = self.project / "private.yaml"
        self.config.write_text("files:\n  - ~/Documents/notes.txt\n")
        self.local = self.home / "Documents/notes.txt"
        self.local.parent.mkdir()
        self.local.write_text("private document\n")
        self.saved = self.repo / ".git/rocky-sync-private/Documents/notes.txt"

    def run_transfer(self, action, *options, check=True):
        return subprocess.run(
            ["python3", str(SCRIPT), action, "--config", str(self.config),
             "--repo", str(self.repo), "--project", str(self.project), *options],
            env={**os.environ, "HOME": str(self.home)},
            text=True, capture_output=True, check=check,
        )

    def test_backup_usb_restore_and_conflicts(self):
        self.run_transfer("backup", "--dry-run")
        self.assertFalse(self.saved.exists())
        self.run_transfer("backup")
        self.assertEqual(self.saved.read_text(), "private document\n")
        self.assertEqual(stat.S_IMODE(self.saved.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.saved.parents[1].stat().st_mode), 0o700)
        subprocess.run(["git", "-C", str(self.repo), "add", "-A"], check=True)
        self.assertEqual(subprocess.check_output(
            ["git", "-C", str(self.repo), "diff", "--cached", "--name-only"], text=True), "")

        result = self.run_transfer("restore")
        self.assertIn("local file exists", result.stderr)
        self.assertEqual(self.local.read_text(), "private document\n")
        self.local.unlink()
        self.run_transfer("restore", "--dry-run")
        self.assertFalse(self.local.exists())
        self.run_transfer("restore")
        self.assertEqual(self.local.read_text(), "private document\n")
        self.assertEqual(stat.S_IMODE(self.local.stat().st_mode), 0o600)

        other = self.root / "other-repo"
        other.mkdir()
        subprocess.run(["git", "init", "-q", str(other)], check=True)
        shutil.copytree(self.saved.parents[1], other / ".git/rocky-sync-private")
        self.repo = other
        self.local.unlink()
        self.run_transfer("restore")
        self.assertEqual(self.local.read_text(), "private document\n")

    def test_missing_and_invalid_sources(self):
        result = self.run_transfer("restore")
        self.assertIn("folder not found", result.stderr)
        self.local.unlink()
        result = self.run_transfer("backup")
        self.assertIn("source missing", result.stderr)
        self.assertFalse(self.saved.exists())
        for value in ("~/.ssh/id_rsa", "~/.config/app/passwords", "../outside", "~/cache/item",
                      "~/Documents/test-cred", "~/.env", "~/Documents/history.txt"):
            self.config.write_text(f"files:\n  - {value}\n")
            self.assertNotEqual(self.run_transfer("backup", check=False).returncode, 0, value)
        self.config.write_text("files: false\n")
        self.assertNotEqual(self.run_transfer("backup", check=False).returncode, 0)

    def test_directory_backup_restore_and_conflicts(self):
        directory = self.home / "Documents/work"
        (directory / "nested/empty").mkdir(parents=True)
        (directory / "note.txt").write_text("work note\n")
        (directory / "nested/data.txt").write_text("nested data\n")
        self.config.write_text("files:\n  - ~/Documents/work\n")

        self.run_transfer("backup")
        saved = self.repo / ".git/rocky-sync-private/Documents/work"
        self.assertEqual((saved / "note.txt").read_text(), "work note\n")
        self.assertEqual((saved / "nested/data.txt").read_text(), "nested data\n")
        self.assertTrue((saved / "nested/empty").is_dir())
        self.assertEqual(stat.S_IMODE((saved / "nested").stat().st_mode), 0o700)

        shutil.rmtree(directory)
        (directory / "nested").mkdir(parents=True)
        (directory / "nested/data.txt").write_text("local change\n")
        self.run_transfer("restore")
        self.assertEqual((directory / "note.txt").read_text(), "work note\n")
        self.assertEqual((directory / "nested/data.txt").read_text(), "local change\n")
        self.assertTrue((directory / "nested/empty").is_dir())
        self.assertEqual(stat.S_IMODE((directory / "nested").stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE((directory / "nested/empty").stat().st_mode), 0o700)

    def test_directory_rejects_symlinks_and_sensitive_paths(self):
        directory = self.home / "Documents/work"
        directory.mkdir(parents=True)
        outside = self.root / "outside.txt"
        outside.write_text("outside\n")
        (directory / "link.txt").symlink_to(outside)
        self.config.write_text("files:\n  - ~/Documents/work\n")
        self.assertNotEqual(self.run_transfer("backup", check=False).returncode, 0)

        (directory / "link.txt").unlink()
        (directory / "token.txt").write_text("sensitive\n")
        self.assertNotEqual(self.run_transfer("backup", check=False).returncode, 0)
        self.assertEqual(outside.read_text(), "outside\n")

    def test_symlinks_are_rejected(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "notes.txt").write_text("outside\n")
        self.local.unlink()
        self.local.symlink_to(outside / "notes.txt")
        self.assertNotEqual(self.run_transfer("backup", check=False).returncode, 0)
        self.local.unlink()
        self.local.write_text("safe\n")
        self.run_transfer("backup")
        self.local.unlink()
        self.local.symlink_to(outside / "notes.txt")
        self.assertNotEqual(self.run_transfer("restore", check=False).returncode, 0)
        self.assertEqual((outside / "notes.txt").read_text(), "outside\n")


if __name__ == "__main__":
    unittest.main()
