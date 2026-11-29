#!/usr/bin/env bash
# Builds the host Lua tools, compiles every app to bytecode (apps.pak) and
# runs each app in the simulator. Used by CI; agents can run it too:
#
#   tools/check_apps.sh            # check only
#   tools/check_apps.sh dist       # also leave dist/apps.pak
#
# In CI, APP_VERSIONS names the apps.json from tools/versions.py.
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build
SRC=$(ls firmware/lib/lua/src/l*.c)
cc -O2 -Ifirmware/lib/lua/src -o build/luac_min tools/luac_min.c $SRC -lm
cc -O2 -Ifirmware/lib/lua/src -o build/lua_run tools/lua_run.c $SRC -lm

out_dir="${1:-build}"
python3 tools/pack_apps.py --luac build/luac_min --out "$out_dir/apps.pak" \
  ${APP_VERSIONS:+--versions "$APP_VERSIONS"} apps

for app in apps/*/; do
  build/lua_run tools/app_sim.lua "${app%/}"
done
