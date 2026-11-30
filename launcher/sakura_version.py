# Injects SAKURA_LAUNCHER_VERSION, SAKURA_LAUNCHER_VERSION_NAME and SAKURA_REPO
# into the launcher build. launcher/build.sh copies this file into the build
# tree as support_files/sakura_version.py (listed in launcher/sakura.ini).
#
# CI sets LAUNCHER_VERSION (build code, yymmddNNN) and LAUNCHER_VERSION_NAME
# (MAJOR.MINOR.yymmddNNN) from tools/versions.py. build.sh sets SAKURA_REPO
# ("owner/repo", where "Update Launcher" looks for releases). Local builds get
# version 0, so any release counts as newer.
import os
import re

Import("env")  # noqa: F821  (provided by PlatformIO)

version = os.environ.get("LAUNCHER_VERSION", "0").strip() or "0"
if not version.isdigit():
    raise SystemExit("LAUNCHER_VERSION must be a whole number, got: " + version)
name = os.environ.get("LAUNCHER_VERSION_NAME", "").strip() or "0.0.0"
if not re.match(r"^\d+\.\d+\.\d+$", name):
    raise SystemExit("LAUNCHER_VERSION_NAME must look like 0.1.261129001, got: " + name)
repo = os.environ.get("SAKURA_REPO", "").strip()

print("Sakura launcher version: %s (%s), update repo: %s" % (name, version, repo or "(none)"))

env.Append(  # noqa: F821
    CPPDEFINES=[
        ("SAKURA_LAUNCHER_VERSION", version),
        ("SAKURA_LAUNCHER_VERSION_NAME", env.StringifyMacro(name)),  # noqa: F821
        ("SAKURA_REPO", env.StringifyMacro(repo)),  # noqa: F821
    ]
)
