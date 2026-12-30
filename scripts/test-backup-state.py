#!/usr/bin/env python3
import datetime
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("backup-state.py")


class BackupStateTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.repo = self.root / "backup"
        self.bin = self.root / "bin"
        for path in (self.repo / "config/machines", self.repo / "dotfiles",
                     self.repo / ".git/rocky-sync-private/sub", self.bin):
            path.mkdir(parents=True)
        (self.repo / "config/machines/one.yaml").write_bytes(b"test")
        (self.repo / "dotfiles/dot_a").write_bytes(b"hello")
        (self.repo / ".git/config").write_bytes(b"git")
        (self.repo / ".git/rocky-sync-private/sub/document").write_bytes(b"0123456789")
        (self.repo / "state.yml").write_bytes(b"not counted")
        (self.repo / "link").symlink_to(self.root, target_is_directory=True)
        executable = self.bin / "chezmoi"
        executable.write_text("#!/bin/sh\nprintf 'first\\0second\\0'\n")
        executable.chmod(0o755)

    def run_report(self, check=True):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--repo", str(self.repo)],
            env={**os.environ, "PATH": str(self.bin)}, capture_output=True, text=True, check=check,
        )

    def test_counts_sizes_and_private_metadata(self):
        result = self.run_report()
        report = dict(line.split(": ", 1) for line in result.stdout.splitlines())
        self.assertEqual(report["files"], "4")
        self.assertEqual(report["directories"], "6")
        self.assertEqual(report["symlinks"], "1")
        self.assertEqual(report["size_bytes"], "22")
        self.assertEqual(report["size_mb"], "0.000022")
        self.assertEqual(report["size_gb"], "0.000000022")
        self.assertEqual(report["registered_machines"], "1")
        self.assertEqual(report["chezmoi_targets"], "2")
        self.assertEqual(report["private_files"], "1")
        self.assertEqual(report["private_directories"], "1")
        self.assertEqual(report["private_size_bytes"], "10")
        self.assertEqual(report["private_size_mb"], "0.000010")
        self.assertEqual(report["private_size_gb"], "0.000000010")
        datetime.datetime.fromisoformat(report["generated_at_utc"].strip('"'))
        self.assertNotIn("document", result.stdout)

    def test_missing_chezmoi_and_broken_source(self):
        (self.bin / "chezmoi").unlink()
        result = self.run_report()
        self.assertIn("chezmoi_targets: null", result.stdout)
        self.assertIn("chezmoi unavailable", result.stderr)
        (self.repo / "dotfiles/dot_a").unlink()
        (self.repo / "dotfiles").rmdir()
        (self.repo / "dotfiles").symlink_to(self.root, target_is_directory=True)
        result = self.run_report(check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("dotfiles source must not be a symlink", result.stderr)


if __name__ == "__main__":
    unittest.main()
