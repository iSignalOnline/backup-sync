#!/usr/bin/env python3
"""Back up and restore browser settings and bookmarks.

Only allowlisted preferences, bookmarks and an extension list are exported:
never passwords, cookies, history or sessions.

State is one set per browser (state/browsers/<name>/), independent of how the
browser was packaged. A per-machine record of what was last seen
(<backup>/.git/browser-sync.json) makes sure that apply only restores incoming
changes and that export only publishes local ones.
"""
import argparse
import configparser
import glob
import hashlib
import json
import os
import re
import shutil
import sys
import time
from pathlib import Path

from config import deep_merge, load

TOR_PROFILE = "Browser/TorBrowser/Data/Browser/profile.default"

DEFAULT_PATHS = {
    "chrome": [
        "~/.config/google-chrome",
        "~/.var/app/com.google.Chrome/config/google-chrome",
    ],
    "edge": [
        "~/.config/microsoft-edge",
        "~/.var/app/com.microsoft.Edge/config/microsoft-edge",
    ],
    "firefox": [
        "~/.mozilla/firefox",
        "~/.config/mozilla/firefox",
        "~/snap/firefox/common/.mozilla/firefox",
        "~/.var/app/org.mozilla.firefox/.mozilla/firefox",
        "~/.var/app/org.mozilla.firefox/config/mozilla/firefox",
    ],
    "tor": [
        f"~/.local/share/torbrowser/tbb/*/tor-browser*/{TOR_PROFILE}",
        f"~/.var/app/org.torproject.torbrowser-launcher/data/torbrowser/tbb/*/tor-browser*/{TOR_PROFILE}",
        f"~/tor-browser*/{TOR_PROFILE}",
    ],
}
CHROMIUM = ("chrome", "edge")

# Chromium guards homepage, search engine and startup pages with per-machine
# signatures, so those cannot be restored and are not listed.
CHROMIUM_PREFS = (
    "autofill.credit_card_enabled",
    "autofill.profile_enabled",
    "bookmark_bar.show_on_all_tabs",
    "browser.show_home_button",
    "browser.theme.color_scheme",
    "credentials_enable_service",
    "download.prompt_for_download",
    "enable_do_not_track",
    "intl.accept_languages",
    "intl.selected_languages",
    "search.suggest_enabled",
    "spellcheck.dictionaries",
    "translate.enabled",
    "webkit.webprefs.default_fixed_font_size",
    "webkit.webprefs.default_font_size",
    "webkit.webprefs.minimum_font_size",
)

MOZILLA_PREFS = (
    "browser.download.useDownloadDir",
    "browser.newtabpage.activity-stream.show",
    "browser.search.suggest.",
    "browser.security_level.security_slider",
    "browser.startup.homepage",
    "browser.startup.page",
    "browser.tabs.",
    "browser.toolbars.",
    "browser.uiCustomization.state",
    "browser.urlbar.suggest.",
    "dom.security.https_only_mode",
    "extensions.activeThemeID",
    "font.",
    "general.smoothScroll",
    "intl.accept_languages",
    "intl.locale.requested",
    "layout.spellcheckDefault",
    "media.autoplay.",
    "network.cookie.cookieBehavior",
    "permissions.default.",
    "privacy.",
    "sidebar.",
    "signon.rememberSignons",
)
# Bookkeeping values that change constantly or identify the machine.
VOLATILE_PREF = re.compile(
    r"last|migrat|timestamp|count|uuid|token|clientid|version|homepage_override|purge_trackers|"
    r"sanitize\.pending|backupState|_ever_|has-used|didForce", re.I)
PREF_LINE = re.compile(r'^user_pref\("([^"]+)",.*\);$')

MOZILLA_FILES = ("chrome/userChrome.css", "chrome/userContent.css", "handlers.json", "containers.json")
SYNCED_BOOKMARKS = "synced-bookmarks.jsonlz4"


def log(message):
    print(f"browsers: {message}", flush=True)


def warn(message):
    print(f"browsers: WARNING: {message}", file=sys.stderr, flush=True)


def digest(data):
    return None if data is None else hashlib.sha256(data).hexdigest()


def read(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


# --- profile discovery ----------------------------------------------------
def mozilla_default_profile(root):
    ini = configparser.ConfigParser(interpolation=None, strict=False)
    ini.read(root / "profiles.ini", encoding="utf-8")
    profiles = [ini[s] for s in ini.sections() if s.startswith("Profile") and "Path" in ini[s]]
    wanted = [ini[s]["Default"] for s in ini.sections() if s.startswith("Install") and "Default" in ini[s]]
    wanted += [p["Path"] for p in profiles if p.get("Default") == "1"]
    if len(profiles) == 1:
        wanted.append(profiles[0]["Path"])
    for name in wanted:
        path = root / name  # an absolute name replaces root
        if path.is_dir():
            return path
    return None


def resolve_profile(browser, path):
    if browser in CHROMIUM:
        if (path / "Default").is_dir():
            return path / "Default"
        is_profile = (path / "Preferences").is_file() or (path / "Bookmarks").is_file()
        return path if is_profile else None
    if (path / "profiles.ini").is_file():
        return mozilla_default_profile(path)
    return path if (path / "prefs.js").is_file() else None


def find_profile(browser, configured):
    found = []
    for pattern in configured or DEFAULT_PATHS[browser]:
        for match in sorted(glob.glob(os.path.expanduser(pattern))):
            profile = resolve_profile(browser, Path(match))
            if profile and profile not in found:
                found.append(profile)
    if not found:
        return None
    settings = "Preferences" if browser in CHROMIUM else "prefs.js"

    def used(profile):
        path = profile / settings
        return path.stat().st_mtime if path.is_file() else 0

    best = max(found, key=used)
    if len(found) > 1:
        others = ", ".join(str(p) for p in found if p != best)
        warn(f"{browser}: using most recently used profile {best}; ignoring {others}")
    return best


def is_running(browser, profile):
    lock = profile.parent / "SingletonLock" if browser in CHROMIUM else profile / "lock"
    return os.path.lexists(lock)


# --- reading a profile ----------------------------------------------------
def to_json(value):
    return (json.dumps(value, indent=3, sort_keys=True, ensure_ascii=False) + "\n").encode()


def load_json(data):
    return json.loads(data.decode("utf-8"))


def strip_volatile(node):
    if isinstance(node, dict):
        return {k: strip_volatile(v) for k, v in node.items() if k not in ("date_last_used", "sync_metadata")}
    if isinstance(node, list):
        return [strip_volatile(v) for v in node]
    return node


def chromium_prefs(data):
    selected = {}
    for dotted in CHROMIUM_PREFS:
        node = data
        for part in dotted.split("."):
            if not isinstance(node, dict) or part not in node:
                break
            node = node[part]
        else:
            selected[dotted] = node
    return selected


def mozilla_prefs(data):
    lines = {}
    for line in data.decode("utf-8", errors="replace").splitlines():
        match = PREF_LINE.match(line)
        if match and match[1].startswith(MOZILLA_PREFS) and not VOLATILE_PREF.search(match[1]):
            lines[match[1]] = line
    return lines


def chromium_extensions(profile):
    names = []
    for directory in sorted((profile / "Extensions").glob("*")):
        for manifest in sorted(directory.glob("*/manifest.json"))[-1:]:
            name = load_json(manifest.read_bytes()).get("name", "")
            names.append(f"{directory.name} {name}")
    return names


def mozilla_extensions(profile):
    data = read(profile / "extensions.json")
    if data is None:
        return []
    return sorted(
        f"{a['id']} {(a.get('defaultLocale') or {}).get('name', '')}"
        for a in load_json(data).get("addons", [])
        if a.get("location") == "app-profile"
    )


def collect(browser, profile):
    """Return {state file name: bytes} for what this profile currently holds."""
    files = {}
    if browser in CHROMIUM:
        data = read(profile / "Bookmarks")
        if data is not None:
            files["Bookmarks"] = to_json(strip_volatile(load_json(data)))
        data = read(profile / "Preferences")
        if data is not None:
            files["preferences.json"] = to_json(chromium_prefs(load_json(data)))
        extensions = chromium_extensions(profile)
    else:
        data = read(profile / "prefs.js")
        if data is not None:
            prefs = mozilla_prefs(data)
            files["prefs.js"] = "".join(f"{prefs[k]}\n" for k in sorted(prefs)).encode()
        # places.sqlite holds history too; Firefox's own backups hold bookmarks only.
        backups = sorted((profile / "bookmarkbackups").glob("bookmarks-*.jsonlz4"))
        if backups:
            files["bookmarks.jsonlz4"] = backups[-1].read_bytes()
        for name in MOZILLA_FILES:
            data = read(profile / name)
            if data is not None:
                files[name] = data
        extensions = mozilla_extensions(profile)
    if extensions:
        files["extensions.txt"] = "".join(f"{line}\n" for line in extensions).encode()
    return files


# --- writing --------------------------------------------------------------
def write(path, data, backups):
    if path.is_symlink():
        raise ValueError(f"refusing to write through symlink: {path}")
    mode = 0o600
    if path.is_file():
        mode = path.stat().st_mode & 0o777
        saved = Path(f"{backups}/{time.strftime('%Y%m%d-%H%M%S')}{path.absolute()}")
        saved.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, saved)
        log(f"backed up {path} -> {saved}")
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".sync-tmp")
    temporary.write_bytes(data)
    temporary.chmod(mode)
    os.replace(temporary, path)
    log(f"wrote {path}")


def restored(browser, profile, name, data):
    """Return (destination, new content) for one state file, or None."""
    if browser in CHROMIUM:
        if name == "Bookmarks":
            current = read(profile / name)
            if current is not None and to_json(strip_volatile(load_json(current))) == data:
                return None
            return profile / name, data
        if name != "preferences.json":
            return None
        current = read(profile / "Preferences")
        merged = {} if current is None else load_json(current)
        incoming = load_json(data)
        changed = False
        for dotted, value in incoming.items():
            if dotted not in CHROMIUM_PREFS or chromium_prefs(merged).get(dotted) == value:
                continue
            *parents, key = dotted.split(".")
            node = merged
            for part in parents:
                node = node.setdefault(part, {})
            node[key] = value
            changed = True
        return (profile / "Preferences", json.dumps(merged, separators=(",", ":")).encode()) if changed else None

    if name == "prefs.js":
        current = read(profile / name) or b""
        existing = mozilla_prefs(current)
        incoming = {k: v for k, v in mozilla_prefs(data).items() if existing.get(k) != v}
        if not incoming:
            return None
        kept = [
            line for line in current.decode("utf-8", errors="surrogateescape").splitlines()
            if not ((match := PREF_LINE.match(line)) and match[1] in incoming)
        ]
        text = "".join(f"{line}\n" for line in kept + list(incoming.values()))
        return profile / name, text.encode("utf-8", errors="surrogateescape")
    if name == "bookmarks.jsonlz4":
        dest = profile / SYNCED_BOOKMARKS
    elif name in MOZILLA_FILES:
        dest = profile / name
    else:
        return None
    return None if read(dest) == data else (dest, data)


# --- commands -------------------------------------------------------------
def export(browser, profile, state, seen, args):
    for name, local in collect(browser, profile).items():
        path = state / name
        current = read(path)
        record = seen.get(name, {})
        if current != local and args.role != "source":
            if current is not None and record.get("state") != digest(current):
                warn(f"{browser}: {name} has incoming changes not applied yet, not overwriting (run: make apply)")
                continue
            if current is not None and record.get("local") == digest(local):
                continue
        if current != local:
            if args.dry_run:
                print(f"DRY-RUN: would write {path} ({len(local)} bytes)")
                continue
            write(path, local, args.backups)
        seen[name] = {"local": digest(local), "state": digest(local)}


def apply(browser, profile, state, seen, args):
    pending = {}
    for path in sorted(state.rglob("*")):
        name = path.relative_to(state).as_posix()
        if path.is_file() and not path.is_symlink() and seen.get(name, {}).get("state") != digest(path.read_bytes()):
            pending[name] = path.read_bytes()
    changes = {name: restored(browser, profile, name, data) for name, data in pending.items()}
    changes = {name: change for name, change in changes.items() if change}

    if args.pending:
        for dest, _ in changes.values():
            print(f"{browser}: would restore {dest}")
        return
    if changes and is_running(browser, profile):
        warn(f"{browser} is running (or left a stale lock in {profile}); close it and run: make apply")
        return
    for name, (dest, data) in changes.items():
        write(dest, data, args.backups)
        if name == "bookmarks.jsonlz4":
            log(f"{browser}: to load bookmarks, open Manage Bookmarks > Import and Backup > "
                f"Restore > Choose File, and pick {dest}")
    local = collect(browser, profile) if pending else {}
    for name, data in pending.items():
        seen[name] = {"local": digest(local.get(name)), "state": digest(data)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("command", choices=["export", "apply"])
    ap.add_argument("--common", required=True)
    ap.add_argument("--machine", required=True)
    ap.add_argument("--repo", required=True, type=Path)
    ap.add_argument("--backups", required=True)
    ap.add_argument("--role", default="both")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--pending", action="store_true", help="apply: only list what would change")
    args = ap.parse_args()

    settings = deep_merge(load(args.common), load(args.machine)).get("browsers") or {}
    record_file = args.repo / ".git" / "browser-sync.json"
    data = read(record_file)
    record = {} if data is None else load_json(data)
    failed = False

    for browser in DEFAULT_PATHS:
        options = settings.get(browser) or {}
        if options.get("enabled", True) is not True:
            continue
        paths = options.get("profile_paths") or []
        if not isinstance(paths, list):
            warn(f"config error: browsers.{browser}.profile_paths is not a list")
            failed = True
            continue
        state = args.repo / "state" / "browsers" / browser
        if args.command == "apply" and not state.is_dir():
            continue
        try:
            profile = find_profile(browser, paths)
            if profile is None:
                if not args.pending:
                    log(f"{browser}: no profile found, skipping")
                continue
            command = export if args.command == "export" else apply
            command(browser, profile, state, record.setdefault(browser, {}), args)
        except (OSError, ValueError, configparser.Error) as error:
            warn(f"{browser}: {error}")
            failed = True

    if not args.dry_run and not args.pending:
        record_file.write_bytes(to_json(record))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
