#!/usr/bin/env python3
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent


class BrowserSyncTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.tmp = Path(temporary.name)
        self.repo = self.tmp / "repo"
        self.state = self.repo / "state" / "browsers"
        (self.repo / ".git").mkdir(parents=True)

    def put(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def run_sync(self, command, home, *extra, repo=None, config=""):
        machine = self.tmp / "machine.yaml"
        machine.write_text(config)
        return subprocess.run(
            [sys.executable, SCRIPTS / "browsers.py", command,
             "--common", SCRIPTS.parent / "config" / "common.yaml", "--machine", machine,
             "--repo", repo or self.repo, "--backups", self.tmp / "backups", *extra],
            env={**os.environ, "HOME": str(home)}, check=True, capture_output=True, text=True,
        )

    def chrome(self, home, title, profile=".config/google-chrome/Default", homepage="private"):
        directory = home / profile
        self.put(directory / "Bookmarks", json.dumps({"roots": {"name": title}}))
        self.put(directory / "Preferences", json.dumps(
            {"homepage": homepage, "browser": {"show_home_button": True}}))
        return directory

    def test_export_excludes_secrets_and_reads_flatpak_firefox(self):
        root = self.tmp / "a" / ".var/app/org.mozilla.firefox/.mozilla/firefox"
        self.put(root / "profiles.ini", "[Profile0]\nPath=abc.default\nIsRelative=1\nDefault=1\n")
        self.put(root / "abc.default/prefs.js",
                 'user_pref("browser.startup.page", 3);\nuser_pref("services.sync.username", "me@x");\n')
        self.put(root / "abc.default/logins.json", "secret")
        self.chrome(self.tmp / "a", "one")
        self.run_sync("export", self.tmp / "a")
        self.assertEqual((self.state / "firefox/prefs.js").read_text(),
                         'user_pref("browser.startup.page", 3);\n')
        self.assertEqual(sorted(p.name for p in self.state.rglob("*") if p.is_file()),
                         ["Bookmarks", "preferences.json", "prefs.js"])
        self.assertNotIn("private", (self.state / "chrome/preferences.json").read_text())

    def test_only_incoming_changes_are_restored(self):
        a, b = self.tmp / "a", self.tmp / "b"
        source = self.chrome(a, "from-a")
        target = self.chrome(b, "old-b", ".var/app/com.google.Chrome/config/google-chrome/Default", "keep")
        self.run_sync("export", a)
        # A second machine has its own record of what it has seen.
        other = self.tmp / "other"
        (other / ".git").mkdir(parents=True)
        (other / "state").symlink_to(self.repo / "state")

        self.run_sync("export", b, repo=other)
        self.assertIn("from-a", (self.state / "chrome/Bookmarks").read_text())

        lock = target.parent / "SingletonLock"
        lock.symlink_to("host-1")
        self.run_sync("apply", b, repo=other)
        self.assertIn("old-b", (target / "Bookmarks").read_text())
        lock.unlink()

        self.run_sync("apply", b, repo=other)
        self.assertIn("from-a", (target / "Bookmarks").read_text())
        self.assertEqual(json.loads((target / "Preferences").read_text())["homepage"], "keep")

        self.put(source / "Bookmarks", json.dumps({"roots": {"name": "newer-a"}}))
        self.run_sync("apply", a)
        self.assertIn("newer-a", (source / "Bookmarks").read_text())

    def test_configured_path_replaces_defaults(self):
        home = self.tmp / "a"
        self.chrome(home, "default")
        self.chrome(home, "custom", "My Chrome/Profile 1")
        self.run_sync("export", home, config=(
            "browsers:\n  chrome:\n    profile_paths:\n      - ~/My Chrome/Profile 1\n"))
        self.assertIn("custom", (self.state / "chrome/Bookmarks").read_text())


if __name__ == "__main__":
    unittest.main()
