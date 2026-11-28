# Injects FW_VERSION and FW_REPO into the build.
# CI sets FW_VERSION (the build number) and GITHUB_REPOSITORY ("owner/repo").
# Local builds get version 0 and the repo from `git remote get-url origin`.
import os
import re
import subprocess

Import("env")  # noqa: F821  (provided by PlatformIO)

version = os.environ.get("FW_VERSION", "0").strip() or "0"
if not version.isdigit():
    raise SystemExit("FW_VERSION must be a whole number, got: " + version)

repo = os.environ.get("GITHUB_REPOSITORY", "").strip()
if not repo:
    try:
        url = subprocess.check_output(
            ["git", "remote", "get-url", "origin"],
            cwd=env.subst("$PROJECT_DIR"),  # noqa: F821
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        m = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?/?$", url)
        if m:
            repo = m.group(1)
    except Exception:
        pass

print("Firmware version: %s, update repo: %s" % (version, repo or "(none, updates disabled)"))

env.Append(  # noqa: F821
    CPPDEFINES=[
        ("FW_VERSION", version),
        ("FW_REPO", env.StringifyMacro(repo)),  # noqa: F821
    ]
)
