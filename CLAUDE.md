# Instructions for coding agents

This is firmware for an **M5Stack Cardputer ADV** (ESP32-S3, 8 MB flash, no
PSRAM, 240x135 screen, 56-key keyboard). The firmware is a launcher that runs
**Lua apps from the SD card**. Both the firmware and the apps **update
themselves from this repo's GitHub Releases**.

## The one rule that matters

**Every push to `main` that passes CI is shipped to the device automatically.**
GitHub Actions checks and packs the apps, builds the firmware, and publishes a
release. The Cardputer syncs new apps and installs new firmware within a few
hours, or right away when the user picks "Check for updates" (or presses `u`).

- Only push to `main` when the change is finished and passes CI.
- For anything risky or half-done, push to a branch and open a pull request.
  PRs run all checks but are not released. Merging ships.
- To push to `main` without shipping, put `[no release]` in the commit message.

## Git author

Commit as the repo owner, never as Claude or another agent name:

```
git config user.name "Anh Tran"
git config user.email "22552876+anhtr@users.noreply.github.com"
```

Set this in the clone before the first commit (or pass `-c user.name=... -c
user.email=...` on each commit). Credit the agent only with a
`Co-Authored-By:` trailer at the end of the commit message.

## Most work is a Lua app

New features are almost always a new folder in `apps/`. Read
**`docs/APP_API.md`** first: it is the complete list of what apps can do.

- One folder per app: `apps/<name>/main.lua` (name: letters, digits, `-`, `_`).
- First line of `main.lua`: `-- Display Name`.
- Copy `apps/hello` to start. `apps/snake` shows a game loop, `apps/notes` shows
  text input and saving.
- Before pushing, run `tools/check_apps.sh` (needs only a C compiler and
  Python 3). It compiles every app and runs each one in a simulator that
  presses random keys. CI runs the same script and fails on any error.
- App-only changes do not rebuild or reflash the firmware; the device just
  copies the new apps to its SD card.

## Where to work

| Path | Who edits it |
|---|---|
| `apps/` | **You.** All features go here. |
| `docs/APP_API.md` | Keep in sync when the API changes. |
| `src/runtime/api.cpp` | Add new app abilities here (see the end of APP_API.md). Also add a stub in `tools/app_sim.lua`. Don't change existing functions' behavior: apps depend on them. |
| `src/app/` | The launcher screen. May be restyled, but keep "Check for updates", "Re-download apps" and "Wi-Fi settings" reachable. |
| `src/runtime/lua_host.cpp` | Protected. Runs apps, memory limit, freeze detection. |
| `src/main.cpp`, `src/system/` | Protected. Updater, app sync, rollback guard, Wi-Fi, SD. |
| `lib/lua/` | Protected. Vendored Lua 5.4.7 (`LUA_32BITS` = 1; bytecode depends on it). |
| `partitions.csv` | Protected. Changing it needs a USB reflash of every device. |
| `scripts/`, `tools/pack_apps.py`, `tools/luac_min.c`, `.github/workflows/` | Protected. Build and release pipeline. |
| `platformio.ini` | Only add to `lib_deps` (prefer `https://github.com/...git#tag` URLs). |

"Protected" means: do not edit unless the user directly asks for a change to
that system. If a task seems to need a change there, stop and confirm with the
user first: say which file, what you would change, and why, and wait for their
yes before editing. If those files break, the device can stop updating and has
to be fixed over USB.

## Firmware rules (only when you must touch C++)

- `app_setup()` / `app_loop()` in `src/app/` must return quickly; never block
  waiting for input in `app_setup()`.
- Never call `M5Cardputer.update()` from `src/app/`; `main.cpp` does it.
- Do not call `ESP.restart()`, `esp_ota_*`, or `Update.*` outside `src/system/`.
- The firmware must stay under 3 MB (`firmware.bin`); CI fails above that.
- Build: `pio run`. If you cannot build locally (no PlatformIO, or the
  network blocks its downloads), open a PR and let CI build it.

## Safety net (so you understand it, not so you change it)

- A new firmware build starts "unconfirmed". It must keep running for 20 s. If
  it crashes, hangs, or resets first, the bootloader goes back to the previous
  build and that version is skipped by auto-update.
- A Lua app that crashes only shows an error screen; it cannot take the device down.
- Holding `r` while powering on reinstalls the newest firmware release.
- Over USB, any build can always be flashed (power switch off, hold G0, plug in).

## Versioning

Never hand-edit version numbers. CI writes `fw=` and `apps=` into each
release's `version.txt`; each bumps only when its own files changed.
`FW_VERSION` and `FW_REPO` are injected into the firmware at build time.
