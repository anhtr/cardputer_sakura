#!/usr/bin/env bash
# Builds the Sakura launcher (see launcher/README.md):
#
#   upstream M5Launcher      launcher/upstream (pinned submodule, never edited)
#   + our hooks              launcher/patches/*.patch
#   + our own source files   launcher/sakura/  -> src/sakura/
#   + our build env          launcher/sakura.ini -> boards/sakura.ini
#   + our partition table    launcher/partitions.csv -> support_files/sakura_8Mb.csv
#   + version injection      launcher/sakura_version.py -> support_files/
#
# in a scratch git checkout at launcher/.build/tree (git, because upstream's
# build runs `git submodule update`). Results go to launcher/.build/out/:
#   launcher.bin       the app image
#   launcher-full.bin  bootloader + partition table + app, flash at 0x0 over USB
#
# Env: PIO (default: pio), LAUNCHER_ENV (default: sakura-cardputer).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
up="$here/upstream"
tree="$here/.build/tree"
out="$here/.build/out"
env_name="${LAUNCHER_ENV:-sakura-cardputer}"
pio="${PIO:-pio}"

if [ ! -f "$up/platformio.ini" ]; then
    echo "launcher/upstream is empty. Run: git submodule update --init --recursive launcher/upstream" >&2
    exit 1
fi
(cd "$up" && git submodule update -q --init --recursive)
rev="$(git -C "$up" rev-parse HEAD)"
echo "Upstream M5Launcher: $(git -C "$up" describe --tags --always) ($rev)"

# Fresh copy of the pinned upstream commit. The PlatformIO cache (.pio) is kept.
mkdir -p "$here/.build"
if [ ! -d "$tree/.git" ]; then
    rm -rf "$tree"
    git clone -q --no-checkout "$up" "$tree"
fi
git -C "$tree" fetch -q "$up" "$rev"
git -C "$tree" checkout -q -f --detach "$rev"
git -C "$tree" clean -q -ffdx -e .pio

# Upstream's own submodules: clone them from the copies already checked out in
# launcher/upstream instead of downloading them again.
git -C "$tree" submodule init -q
git -C "$tree" config -f .gitmodules --get-regexp '\.path$' | while read -r key path; do
    name="${key#submodule.}"
    name="${name%.path}"
    git -C "$tree" config "submodule.$name.url" "$up/$path"
done
git -c protocol.file.allow=always -C "$tree" submodule update -q --init --recursive

for p in "$here"/patches/*.patch; do
    echo "Applying $(basename "$p")"
    git -C "$tree" apply --whitespace=nowarn "$p"
done
mkdir -p "$tree/src/sakura"
cp "$here"/sakura/*.cpp "$here"/sakura/*.h "$tree/src/sakura/"
cp "$here/sakura.ini" "$tree/boards/sakura.ini"
cp "$here/partitions.csv" "$tree/support_files/sakura_8Mb.csv"
cp "$here/sakura_version.py" "$tree/support_files/sakura_version.py"

# Where "Update Launcher" looks for releases: this repo.
if [ -z "${SAKURA_REPO:-}" ]; then
    SAKURA_REPO="${GITHUB_REPOSITORY:-}"
    if [ -z "$SAKURA_REPO" ]; then
        url="$(git -C "$here/.." remote get-url origin 2>/dev/null || true)"
        SAKURA_REPO="$(printf '%s' "$url" | sed -nE 's#.*github\.com[:/]([^/]+/[^/]+)/?$#\1#p' | sed 's#\.git$##')"
    fi
fi
export SAKURA_REPO

(cd "$tree" && "$pio" run -e "$env_name")

mkdir -p "$out"
cp "$tree/.pio/build/$env_name/firmware.bin" "$out/launcher.bin"
cp "$tree/Launcher-$env_name.bin" "$out/launcher-full.bin"
ls -l "$out"
