#!/usr/bin/env python3
"""Packs the apps/ folder into apps.pak for the Cardputer to download.

Every .lua file is compiled to bytecode (.luac) with tools/luac_min, so a
syntax error in any app fails the build. Other files (data, images) are copied
as-is. A title.txt is generated from the first "-- " comment line of main.lua,
a version.txt from the app's version (see tools/versions.py; without
--versions it is just the MAJOR.MINOR from the "-- version: X.Y" line), and a
category.txt from the "-- category: name" line, which every app must have.
The allowed names are listed in tools/app_categories.txt. A network.txt says
what the app needs from the network ("none", "wifi" or "https"), from an
optional "-- network: wifi" line; without one it is "none".

    python3 tools/pack_apps.py --luac build/luac_min --out dist/apps.pak \
        [--versions dist/apps.json] apps

apps.pak format (read by src/system/app_sync.cpp):
    "CPK1\\n"
    then for each file:  "<relative path>\\n<size in bytes>\\n<raw bytes>"
    then "END\\n"
Paths look like "snake/main.luac" and are unpacked under /sd/apps/ on the device.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

NAME_RE = re.compile(r"^[A-Za-z0-9_\-]+$")
PART_RE = re.compile(r"^[A-Za-z0-9_\-. ]+$")
VERSION_LINE_RE = re.compile(r"^--\s*version\s*:?\s*(.*?)\s*$", re.IGNORECASE)
MM_RE = re.compile(r"^\d+\.\d+$")
DEFAULT_APP_VERSION = "0.1"
CATEGORY_LINE_RE = re.compile(r"^--\s*category\s*:?\s*(.*?)\s*$", re.IGNORECASE)
NETWORK_LINE_RE = re.compile(r"^--\s*network\s*:?\s*(.*?)\s*$", re.IGNORECASE)
NETWORK_LEVELS = ("none", "wifi", "https")
CATEGORIES_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "app_categories.txt")


def fail(msg):
    print("pack_apps: " + msg, file=sys.stderr)
    sys.exit(1)


def title_of(main_lua, fallback):
    with open(main_lua, encoding="utf-8", errors="replace") as f:
        first = f.readline().strip()
    if first.startswith("--"):
        t = first.lstrip("-").strip()
        if t:
            return t[:40]
    return fallback


def declared_version(main_lua, app):
    """MAJOR.MINOR from a "-- version: X.Y" line among main.lua's first lines."""
    with open(main_lua, encoding="utf-8", errors="replace") as f:
        for _ in range(10):
            line = f.readline()
            if not line.startswith("--"):
                break
            m = VERSION_LINE_RE.match(line.strip())
            if m:
                if not MM_RE.match(m.group(1)):
                    fail("app '%s': version line must look like '-- version: 0.1', got: %s"
                         % (app, line.strip()))
                return m.group(1)
    return DEFAULT_APP_VERSION


def load_categories(path=CATEGORIES_FILE):
    """Allowed category names: one per line; blank lines and # comments skipped."""
    names = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            name = line.split("#", 1)[0].strip()
            if name:
                names.append(name)
    return names


def declared_category(main_lua, app, allowed):
    """The name from a "-- category: name" line among main.lua's first lines."""
    with open(main_lua, encoding="utf-8", errors="replace") as f:
        for _ in range(10):
            line = f.readline()
            if not line.startswith("--"):
                break
            m = CATEGORY_LINE_RE.match(line.strip())
            if m:
                name = m.group(1).lower()
                if name not in allowed:
                    fail("app '%s': unknown category '%s' (allowed: %s)"
                         % (app, m.group(1), ", ".join(allowed)))
                return name
    fail("app '%s': main.lua needs a '-- category: name' line near the top (allowed: %s)"
         % (app, ", ".join(allowed)))


def declared_network(main_lua, app):
    """What the app needs from the network, from an optional "-- network: wifi"
    line among main.lua's first lines: "none" (no line), "wifi" or "https"."""
    with open(main_lua, encoding="utf-8", errors="replace") as f:
        for _ in range(10):
            line = f.readline()
            if not line.startswith("--"):
                break
            m = NETWORK_LINE_RE.match(line.strip())
            if m:
                level = m.group(1).lower()
                if level not in NETWORK_LEVELS:
                    fail("app '%s': unknown network level '%s' (allowed: %s)"
                         % (app, m.group(1), ", ".join(NETWORK_LEVELS)))
                return level
    return "none"


def app_dirs(apps_dir):
    return [a for a in sorted(os.listdir(apps_dir))
            if os.path.isdir(os.path.join(apps_dir, a)) and not a.startswith(".")]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--luac", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--versions", help="apps.json from tools/versions.py")
    ap.add_argument("apps_dir")
    args = ap.parse_args()

    versions = {}
    if args.versions:
        with open(args.versions, encoding="utf-8") as f:
            versions = json.load(f)
    categories = load_categories()

    entries = []  # (relative path, bytes)
    with tempfile.TemporaryDirectory() as tmp:
        for app in app_dirs(args.apps_dir):
            app_dir = os.path.join(args.apps_dir, app)
            if not NAME_RE.match(app):
                fail("app folder name '%s' may only use letters, digits, - and _" % app)
            main_lua = os.path.join(app_dir, "main.lua")
            if not os.path.isfile(main_lua):
                fail("app '%s' has no main.lua" % app)

            for root, dirs, files in os.walk(app_dir):
                dirs[:] = sorted(d for d in dirs if not d.startswith("."))
                for name in sorted(files):
                    if name.startswith("."):
                        continue
                    src = os.path.join(root, name)
                    rel = os.path.relpath(src, args.apps_dir).replace(os.sep, "/")
                    for part in rel.split("/"):
                        if not PART_RE.match(part) or part in (".", ".."):
                            fail("unsupported file name: " + rel)
                    if name.endswith(".lua"):
                        out = os.path.join(tmp, rel.replace("/", "__") + "c")
                        r = subprocess.run([args.luac, src, out], capture_output=True, text=True)
                        if r.returncode != 0:
                            fail("Lua error in %s\n%s" % (rel, r.stderr.strip()))
                        with open(out, "rb") as f:
                            entries.append((rel + "c", f.read()))
                    else:
                        with open(src, "rb") as f:
                            entries.append((rel, f.read()))

            entries.append((app + "/title.txt", title_of(main_lua, app).encode("utf-8")))
            version = versions.get(app) or declared_version(main_lua, app)
            entries.append((app + "/version.txt", version.encode("utf-8")))
            category = declared_category(main_lua, app, categories)
            entries.append((app + "/category.txt", category.encode("utf-8")))
            network = declared_network(main_lua, app)
            entries.append((app + "/network.txt", network.encode("utf-8")))
            print("packed app: %s %s [%s] network=%s" % (app, version, category, network))

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "wb") as f:
        f.write(b"CPK1\n")
        for rel, data in entries:
            f.write(rel.encode("utf-8") + b"\n" + str(len(data)).encode() + b"\n")
            f.write(data)
        f.write(b"END\n")
    print("wrote %s: %d files, %d bytes" % (args.out, len(entries), os.path.getsize(args.out)))


if __name__ == "__main__":
    main()
