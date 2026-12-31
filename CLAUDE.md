# Instructions for coding agents

This is firmware for an **M5Stack Cardputer ADV** (ESP32-S3, 8 MB flash, no
PSRAM, 240x135 screen, 56-key keyboard). It has two parts:

- **The launcher** (`launcher/`): upstream [M5Launcher](https://github.com/bmorcelli/Launcher)
  as a pinned submodule, plus our small additions. It lives in its own flash
  slot, installs firmware updates and puts back the last good build. It
  updates itself from this repo's releases only when asked ("Update Launcher"
  in its Config menu), without needing Sakura. See `launcher/README.md`.
- **The firmware** (`firmware/`, called "Sakura"): runs as the launcher's guest
  and runs **Lua apps from the SD card**. Its home screen is in
  `firmware/src/app/` (the code calls it "the launcher" too; that predates
  the real one).

The firmware and the apps **update themselves from this repo's GitHub
Releases**, the firmware always through the launcher.

**One device, always behind the launcher.** This project targets exactly one
Cardputer ADV, and it always runs the firmware under the launcher. Don't add
backward-compatibility code: no support for other layouts, older devices, or
running the firmware without the launcher. If the firmware finds no launcher
it shows an error screen and stops; keep it that way.

## Related repos

This repo is the code. Two private repos go with it, each with its own
`CLAUDE.md`; follow that file when working there:

- [cardputer_data](https://github.com/anhtr/cardputer_data): files the device
  syncs from its SD card (logs, app data, config snapshots). Read it to see
  what the device actually did.
- [cardputer_notes](https://github.com/anhtr/cardputer_notes): an Obsidian
  vault that explains the launcher, the firmware and each app
  (`docs/apps/<category>/<app>/`). When a change here adds or changes an app
  or how the system works, update the matching notes there too (in a separate
  commit in that repo). This repo's docs stay the source of truth: the vault
  links to them and never copies ADRs.

## Decisions are recorded in `docs/adr/`

Before changing how something works, read the matching record in `docs/adr/`
(index in `docs/adr/README.md`): it says why it is the way it is and what risks
the owner already accepted. When a change makes a new decision of that kind
(architecture, safety trade-off, what runs where), add an ADR in the same
pull request. Don't rewrite an old one; add a new one that supersedes it.

## These instructions are a standard that evolves

This file records how the owner wants the work done today. It is not a set of
commandments to follow blindly. Follow it by default, but when an instruction,
a request, or the code it leads to is not the best practice (less safe, less
clean, slower, harder to maintain), say so before doing the work:

- Push back or ask a question when a request or rule seems wrong for the case
  at hand. Say what you would do instead and why, then let the owner decide.
- Give feedback on this file itself: point out rules that are out of date,
  unclear, or getting in the way, and propose the edit.
- Never quietly work around a rule. Designing around it (for example, putting
  code in the wrong place to avoid a protected file) usually gives worse code
  than asking.
- Once the owner decides, do it their way, and update this file if the
  decision should apply next time.

## The one rule that matters

**Every push to `main` that passes CI is shipped to the device automatically.**
GitHub Actions checks and packs the apps, builds the firmware, and publishes a
release. The Cardputer syncs new apps and installs new firmware within a few
hours, or right away when the user picks "Check for updates" (in Settings).

- Only push to `main` when the change is finished and passes CI.
- For anything risky or half-done, push to a branch and open a pull request.
  PRs run all checks but are not released. Merging ships.
- To push to `main` without shipping, put `[no release]` in the commit message.

## Branches

- Each session (new, after `/clear`, or after a PR merges) starts a new
  branch from the latest `main`.
- One branch per PR: keep it until that PR merges, never reuse it for another.
- After a merge, delete stale local branches.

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
- First line of `main.lua`: `-- Display Name`. Second: `-- version: 0.1`.
  Third: `-- category: games` (list in `docs/APP_API.md`; CI rejects others).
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
| `docs/adr/` | **You.** Add a record for each new decision (see above). |
| `firmware/src/runtime/memory_policy.h` | RAM limits for apps (max, reserve, minimum). Tuning numbers; measure before lowering the reserve. |
| `.vscode/`, `.claude/settings.json`, `.gitattributes`, `.luarc.json`, `docs/DEV_SETUP.md`, `tools/setup_wsl.sh` | **You.** Dev environment: builds run in WSL, as in CI ([ADR 0031](docs/adr/0031-local-dev-in-wsl.md)). |
| `tools/app_categories.txt` | The allowed app categories. Add one when nothing fits; update `docs/APP_API.md` too. |
| `tests/` | **You.** Host tests (Python 3, git, a C++ compiler). Run `python3 -m unittest discover -s tests`. CI runs them. Add tests here for logic that can run without a device. |
| `firmware/src/runtime/api.cpp` | Add new app abilities here (see the end of APP_API.md). Also add a stub in `tools/app_sim.lua`. Don't change existing functions' behavior: apps depend on them. |
| `firmware/src/app/` | The home screen. May be restyled, but keep "Check for updates", "Re-download apps", "Wi-Fi settings" and "About" reachable (they live in its Settings submenu). |
| `firmware/src/runtime/lua_host.cpp` | Protected. Runs apps, counts their memory, freeze detection. (The limits themselves are in `memory_policy.h`.) |
| `firmware/src/main.cpp`, `firmware/src/system/` | Protected. Updater, app sync, rollback guard, launcher link, Wi-Fi, SD. |
| `launcher/sakura/`, `launcher/patches/`, `launcher/build.sh`, `launcher/sakura.ini`, `launcher/partitions.csv`, `launcher/sakura_version.py` | Protected. Our launcher additions: installs Sakura updates, rolls back, updates itself. A bug here needs USB to fix. Keep in sync with `firmware/src/system/launcher_link.cpp` (contract in `launcher/README.md`). |
| `companions/` | **You.** Programs for other boards that an app talks to (ADR 0052). Not firmware for the Cardputer: they never update by themselves, and the owner installs them over USB. |
| `launcher/upstream/` | Never edit. Pinned M5Launcher submodule; change upstream behavior with a patch in `launcher/patches/`, and update it as `launcher/README.md` describes. |
| `firmware/lib/lua/` | Protected. Vendored Lua 5.4.7 (`LUA_32BITS` = 1; bytecode depends on it). |
| `scripts/`, `tools/pack_apps.py`, `tools/versions.py`, `tools/luac_min.c`, `.github/workflows/` | Protected. Build and release pipeline. |
| `VERSION` | Bump MINOR for a new firmware feature (see Versioning). |
| `firmware/platformio.ini` | Only add to `lib_deps` (prefer `https://github.com/...git#tag` URLs). |

"Protected" means: do not edit unless the user directly asks for a change to
that system. If those files break, the device can stop updating and has to be
fixed over USB. The rule exists to guard that recovery path, not to keep code
out of these files.

**Ask once, then do it right.** If the clean solution needs a change in a
protected file, do not design around it. Stop and confirm with the user first:
say which file, what you would change, and why, and wait for their yes before
editing. Offer the workaround only as a second choice, and say what it costs.

**Protected changes go through a pull request**, never straight to `main`, even
with the user's yes. The owner gives the go-ahead to merge. In the PR, say what
was checked (host tests, build, size) and what could not be (anything that
needs hardware). Point out when the change touches the updater, app sync,
Wi-Fi or the rollback guard: a bug there can let the device boot fine but stop
updating, which the rollback guard does not catch, so the owner may want to
try it on a device before merging.

**Keep the protected area small.** When a protected file mixes risky code with
plain tuning or policy, propose moving the safe part into an unprotected file
(as was done for `memory_policy.h`) so later changes need no approval.

## Firmware rules (only when you must touch C++)

- `app_setup()` / `app_loop()` in `firmware/src/app/` must return quickly; never block
  waiting for input in `app_setup()`.
- Never call `M5Cardputer.update()` from `firmware/src/app/`; `main.cpp` does it.
- Do not call `ESP.restart()`, `esp_ota_*`, or `Update.*` outside `firmware/src/system/`.
- Never run `pio run -t upload` (or flash `firmware.bin` over USB in any way):
  it writes over the launcher at 0x10000. Install local builds from the SD card
  (`docs/DEV_SETUP.md`).
- The firmware must stay under 3 MB (`firmware.bin`); CI fails above that. The
  launcher grows Sakura's slot when an update needs more room.
- The launcher must fit its slot (`app0` in `launcher/partitions.csv`, now
  1.75 MB); CI fails above that. Raising it is fine but needs a USB reflash of
  `launcher-full.bin` and a reinstall of Sakura from the SD card.
- Host tests: `python3 -m unittest discover -s tests` (no device needed).
- Build: `pio run -d firmware` and `launcher/build.sh`. If you cannot build locally (no PlatformIO, or the
  network blocks its downloads), open a PR and let CI build it.

## Safety net (so you understand it, not so you change it)

- A new firmware build starts "unconfirmed". It must keep running for 20 s. If
  it crashes, hangs, or resets first, it goes back to the launcher, which
  reinstalls the last good build (`good.bin` on the SD card). That version is
  then skipped by auto-update.
- A firmware update is only staged on the SD card. The launcher checks the
  file before it erases anything, so a broken download or a power loss cannot
  leave the device without a working build.
- A Lua app that crashes only shows an error screen; it cannot take the device down.
- Switching the device off and on always starts the launcher, which can
  install firmware from the SD card. That is the recovery path.
- Over USB, the launcher can always be flashed again (power switch off, hold
  G0, plug in, `launcher-full.bin` at 0x0), then the firmware installed from
  the SD card.

## Versioning

Versions read `MAJOR.MINOR.yymmddNNN`, e.g. `0.2.261129001`: MAJOR.MINOR is
set by hand, then the UTC date and the Nth build of that day, added by CI.
The firmware, the app bundle, the launcher and every app each have their own.

- **MAJOR**: a big milestone. Only bump it when the user asks.
- **MINOR**: bump it in the same commit as a new feature. Firmware: `fw=` in
  `VERSION`. Launcher: `launcher=` in `VERSION`. An app: its `-- version: X.Y` line (second line of `main.lua`,
  new apps start at `0.1`). The app bundle: `apps=` in `VERSION`, rarely.
- Anything else (fixes, tweaks): change no version; the build part moves.
- Never hand-edit the `yymmddNNN` part or `version.txt`.

`tools/versions.py` works it all out in CI. A part's build code goes up only
when its own files (or its MAJOR.MINOR) changed, and a release is published
only when a build code went up. The device compares the plain build code
(`FW_VERSION`, `fw=`/`apps=` in `version.txt`); the full names
(`FW_VERSION_NAME`, `fw_name=`/`apps_name=`, `apps.json`) are for display.
The launcher shows `MAJOR.MINOR`; "About" shows the full versions.
