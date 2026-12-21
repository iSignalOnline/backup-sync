#!/usr/bin/env python3
"""Tiny YAML-subset reader for rocky-sync config (python3 stdlib only).

Supported subset (documented in README):
  - nested maps with 2-space indentation:   key: / key: value
  - scalars: true/false, numbers, plain or 'quoted'/"quoted" strings
  - inline lists:  key: [a, b, c]   and   key: []
  - block lists:   key:  then lines "  - item"
  - comments with # (whole-line, or after a value preceded by a space)
Not supported: anchors, multiline strings, flow maps, tabs.

Usage:
  config.py --common common.yaml --machine machines/<hash>.yaml get sync.dnf
  config.py --common ... --machine ... list dnf.extra_packages
  config.py --common ... --machine ... dump-json
Machine config overrides common config (deep merge for maps).
"""
import argparse
import json
import sys


def parse_scalar(text):
    text = text.strip()
    if text in ("true", "True", "yes"):
        return True
    if text in ("false", "False", "no"):
        return False
    if text in ("null", "~", ""):
        return None
    if len(text) >= 2 and text[0] == text[-1] and text[0] in ("'", '"'):
        return text[1:-1]
    try:
        return int(text)
    except ValueError:
        return text


def strip_comment(text):
    in_single = in_double = False
    for i, ch in enumerate(text):
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double and i > 0 and text[i - 1] == " ":
            return text[:i].rstrip()
    return text


def parse(text):
    root = {}
    stack = [(-1, root)]  # (indent, container)
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        raw = lines[i]
        i += 1
        if "\t" in raw[: len(raw) - len(raw.lstrip())]:
            raise ValueError("tabs are not supported in config YAML; use spaces")
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        while stack and indent <= stack[-1][0]:
            stack.pop()
        parent = stack[-1][1]
        if stripped.startswith("- "):
            if not isinstance(parent, list):
                raise ValueError(f"list item without a list key: {raw!r}")
            parent.append(parse_scalar(strip_comment(stripped[2:])))
            continue
        if ":" not in stripped:
            raise ValueError(f"expected 'key: value', got: {raw!r}")
        key, _, value = stripped.partition(":")
        key = key.strip()
        value = strip_comment(value).strip()
        if not isinstance(parent, dict):
            raise ValueError(f"mapping entry inside a list is not supported: {raw!r}")
        if value == "":
            # Look ahead: block list, nested map, or empty
            child = {}
            for nxt in lines[i:]:
                if not nxt.strip() or nxt.strip().startswith("#"):
                    continue
                nindent = len(nxt) - len(nxt.lstrip(" "))
                if nindent > indent and nxt.strip().startswith("- "):
                    child = []
                break
            parent[key] = child
            stack.append((indent, child))
        elif value.startswith("[") and value.endswith("]"):
            inner = value[1:-1].strip()
            parent[key] = [parse_scalar(p) for p in inner.split(",")] if inner else []
        else:
            parent[key] = parse_scalar(value)
    return root


def deep_merge(base, override):
    if isinstance(base, dict) and isinstance(override, dict):
        out = dict(base)
        for k, v in override.items():
            out[k] = deep_merge(out[k], v) if k in out else v
        return out
    return override


def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return parse(fh.read())
    except FileNotFoundError:
        return {}


def lookup(data, dotted):
    node = data
    for part in dotted.split("."):
        if not isinstance(node, dict) or part not in node:
            return None
        node = node[part]
    return node


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--common", default="")
    ap.add_argument("--machine", default="")
    ap.add_argument("command", choices=["get", "list", "dump-json"])
    ap.add_argument("key", nargs="?", default="")
    args = ap.parse_args()

    data = deep_merge(load(args.common), load(args.machine))

    if args.command == "dump-json":
        print(json.dumps(data))
        return 0
    value = lookup(data, args.key)
    if args.command == "get":
        if value is None:
            print("")
        elif isinstance(value, bool):
            print("true" if value else "false")
        elif isinstance(value, (dict, list)):
            print(json.dumps(value))
        else:
            print(value)
        return 0
    # list
    if value is None:
        return 0
    if not isinstance(value, list):
        print(f"config error: {args.key} is not a list", file=sys.stderr)
        return 1
    for item in value:
        print(item)
    return 0


if __name__ == "__main__":
    sys.exit(main())
