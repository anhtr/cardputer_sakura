#!/usr/bin/env python3
"""Works out this build's version numbers. Run by CI before building.

Every version looks like MAJOR.MINOR.yymmddNNN, for example 0.2.261129001:

    MAJOR.MINOR  set by hand: VERSION (firmware, app bundle) and the
                 "-- version: X.Y" line in each apps/<name>/main.lua
    yymmddNNN    the build code, set here: the UTC date, then the Nth build
                 of that day (001, 002, ...)

The build code is what devices compare (it is a plain number, so firmware
already in the field understands it). It only goes up when that part's own
files or its MAJOR.MINOR changed since the previous release; otherwise the
old version is kept.
Each app's code is the bundle code of the release where that app last changed.

    python3 tools/versions.py --prev prev.txt --prev-apps prev_apps.json \\
        --apps-json dist/apps.json --env "$GITHUB_ENV"

prev.txt / prev_apps.json are the previous release's version.txt / apps.json
(missing files are fine). Writes FW_VERSION, FW_VERSION_NAME, APPS_VERSION,
APPS_VERSION_NAME, APP_VERSIONS (path of apps.json) and SHIP (1 if a build
code went up, so the build is worth releasing) as KEY=value lines.
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pack_apps import app_dirs, declared_version  # noqa: E402

# launcher/ too: it is installed over USB from the release's launcher-full.bin,
# so a launcher-only change must still publish a release. The device then
# re-installs an unchanged firmware build once, which is harmless.
FW_PATHS = ["firmware", "launcher"]
APPS_PATHS = ["apps", "tools"]

# Releases before this scheme were numbered 1, 2, ... 10. The last of them
# (fw=10, apps=10) counts as 0.1.261128010.
LEGACY_CODE = 261128010
LEGACY_NAME = "0.1.261128010"

MM_RE = re.compile(r"^\d+\.\d+$")
NAME_RE = re.compile(r"^\d+\.\d+\.\d{9}$")


def fail(msg):
    print("versions: " + msg, file=sys.stderr)
    sys.exit(1)


def read_kv(path):
    out = {}
    if path and os.path.isfile(path):
        with open(path, encoding="utf-8") as f:
            for line in f:
                k, sep, v = line.strip().partition("=")
                if sep:
                    out[k.strip()] = v.strip()
    return out


def read_major_minor(root):
    kv = read_kv(os.path.join(root, "VERSION"))
    for key in ("fw", "apps"):
        if not MM_RE.match(kv.get(key, "")):
            fail("VERSION needs a line '%s=MAJOR.MINOR', e.g. %s=0.1" % (key, key))
    return kv["fw"], kv["apps"]


def next_code(prev, today):
    """Next build code after `prev` for a build made on `today` (yymmdd int).

    `prev` is the newest release, so codes are unique only because builds of
    main run one at a time (the workflow's concurrency group), and the
    publish step refuses to release if a newer release appeared meanwhile.
    """
    code = today * 1000 + 1 if prev // 1000 != today else prev + 1
    if code <= prev:  # clock behind the last release: never go backwards
        code = prev + 1
    if code % 1000 == 0:
        fail("more than 999 builds on %06d" % (code // 1000))
    return code


def parse_prev(kv, key):
    """(raw number, code, name) of one part of the previous release."""
    raw = int(kv[key]) if kv.get(key, "").isdigit() else 0
    name = kv.get(key + "_name", "")
    if raw == 0:
        return 0, 0, ""
    if raw < 10 ** 8:  # old numbering
        return raw, LEGACY_CODE, LEGACY_NAME
    if not NAME_RE.match(name):
        name = "0.0.%d" % raw
    return raw, raw, name


def mm_of(name):
    """"0.2.261129001" -> "0.2"."""
    return name.rsplit(".", 1)[0]


def changed(root, prev_sha, paths):
    if not prev_sha:
        return True
    r = subprocess.run(["git", "cat-file", "-e", prev_sha + "^{commit}"], cwd=root,
                       capture_output=True)
    if r.returncode != 0:
        return True
    r = subprocess.run(["git", "diff", "--quiet", prev_sha, "HEAD", "--"] + paths, cwd=root)
    return r.returncode != 0


def compute(root, prev, prev_apps, today):
    """Returns (dict of KEY -> value, per-app versions dict)."""
    fw_mm, apps_mm = read_major_minor(root)
    sha = prev.get("sha", "")

    fw_raw, fw_prev, fw_prev_name = parse_prev(prev, "fw")
    if fw_prev == 0 or mm_of(fw_prev_name) != fw_mm or changed(root, sha, FW_PATHS):
        fw = next_code(fw_prev, today)
        fw_name = "%s.%d" % (fw_mm, fw)
    else:
        fw, fw_name = fw_prev, fw_prev_name

    apps_raw, apps_prev, apps_prev_name = parse_prev(prev, "apps")
    if apps_prev == 0 or mm_of(apps_prev_name) != apps_mm or changed(root, sha, APPS_PATHS):
        apps = next_code(apps_prev, today)
        apps_name = "%s.%d" % (apps_mm, apps)
    else:
        apps, apps_name = apps_prev, apps_prev_name

    per_app = {}
    apps_dir = os.path.join(root, "apps")
    for app in app_dirs(apps_dir):
        if not os.path.isfile(os.path.join(apps_dir, app, "main.lua")):
            continue  # pack_apps.py reports this
        mm = declared_version(os.path.join(apps_dir, app, "main.lua"), app)
        old = prev_apps.get(app, "")
        old_ok = NAME_RE.match(old) and mm_of(old) == mm
        if old_ok and not changed(root, sha, ["apps/" + app]):
            per_app[app] = old  # untouched since the previous release
        elif not prev_apps and apps_prev == LEGACY_CODE and sha and \
                not changed(root, sha, ["apps/" + app]):
            per_app[app] = "%s.%d" % (mm, LEGACY_CODE)  # untouched since the old numbering
        else:
            per_app[app] = "%s.%d" % (mm, apps)  # new or changed in this build

    ship = fw > fw_raw or apps > apps_raw
    env = {
        "FW_VERSION": str(fw),
        "FW_VERSION_NAME": fw_name,
        "APPS_VERSION": str(apps),
        "APPS_VERSION_NAME": apps_name,
        "SHIP": "1" if ship else "0",
    }
    return env, per_app


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--prev", help="previous release's version.txt")
    ap.add_argument("--prev-apps", help="previous release's apps.json")
    ap.add_argument("--apps-json", required=True, help="where to write this build's apps.json")
    ap.add_argument("--env", help="append KEY=value lines here (e.g. $GITHUB_ENV)")
    ap.add_argument("--today", help="yymmdd, default: today in UTC")
    ap.add_argument("--root", default=".")
    args = ap.parse_args()

    today = int(args.today or datetime.datetime.now(datetime.timezone.utc).strftime("%y%m%d"))
    prev = read_kv(args.prev)
    prev_apps = {}
    if args.prev_apps and os.path.isfile(args.prev_apps):
        with open(args.prev_apps, encoding="utf-8") as f:
            prev_apps = json.load(f)

    env, per_app = compute(args.root, prev, prev_apps, today)

    os.makedirs(os.path.dirname(os.path.abspath(args.apps_json)), exist_ok=True)
    with open(args.apps_json, "w", encoding="utf-8") as f:
        json.dump(per_app, f, indent=2, sort_keys=True)
        f.write("\n")
    env["APP_VERSIONS"] = args.apps_json

    if prev:
        print("Previous release: fw=%s (%s) apps=%s (%s) sha=%s" % (
            prev.get("fw"), prev.get("fw_name", "-"), prev.get("apps"),
            prev.get("apps_name", "-"), prev.get("sha")))
    print("This build: fw %s, apps %s, release: %s" % (
        env["FW_VERSION_NAME"], env["APPS_VERSION_NAME"], "yes" if env["SHIP"] == "1" else "no"))
    for app, v in sorted(per_app.items()):
        print("  app %s %s" % (app, v))
    if args.env:
        with open(args.env, "a", encoding="utf-8") as f:
            for k, v in env.items():
                f.write("%s=%s\n" % (k, v))


if __name__ == "__main__":
    main()
