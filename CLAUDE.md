# Instructions for coding agents

This is firmware for an **M5Stack Cardputer ADV** (ESP32-S3, 8 MB flash, 240x135
screen, 56-key keyboard). It is built with PlatformIO (Arduino framework) and
**updates itself from this repo's GitHub Releases**.

## The one rule that matters

**Every push to `main` that compiles is shipped to the device automatically.**
GitHub Actions builds it, publishes release `v<build number>`, and the Cardputer
installs it within a few hours (or right away when the user presses `u`).

So:
- Only push to `main` when the change is finished and compiles.
- For anything risky or half-done, push to a branch and open a pull request.
  PRs are compiled by CI but not released. Merging the PR ships it.
- To push to `main` without shipping, put `[no release]` in the commit message.

## Where to work

| Path | Who edits it |
|---|---|
| `src/app/` | **You.** All features go here. Add files freely. |
| `src/main.cpp` | Protected. Boot order and the update loop. |
| `src/system/` | Protected. Updater, boot guard (rollback), Wi-Fi setup, UI helpers. |
| `partitions.csv` | Protected. Changing it needs a USB reflash of every device. |
| `scripts/version.py` | Protected. Injects the version number. |
| `.github/workflows/` | Protected. The release pipeline. |
| `platformio.ini` | Only add to `lib_deps` (prefer `https://github.com/...git#tag` URLs). Do not change platform, board, partitions or flags. |

"Protected" means: do not edit unless the user explicitly asks for a change to
the update system itself. If those files break, the device can stop updating
and has to be fixed over USB.

## App contract (src/app/app.h)

- `app_setup()` runs once at boot. Return within a few seconds. No waiting for
  user input here; do that from `app_loop()`.
- `app_loop()` runs forever. Keep each call short (well under a second). Long
  jobs should be split into steps or run in a FreeRTOS task.
- Never call `M5Cardputer.update()` in app code. `main.cpp` already calls it
  every loop; just read `M5Cardputer.Keyboard`.
- `app_redraw()` is called after a system screen draws over the display.
  Repaint everything.
- Do not call `ESP.restart()`, `esp_ota_*`, or `Update.*` from app code.
- Use `M5Cardputer.Display` (M5GFX) for drawing. `src/system/ui.h` has simple
  helpers you may use.
- Keyboard notes (M5Cardputer 1.2): typed characters are in
  `keysState().word`; Backspace is `.backspace`; Enter is `.enter`; Esc is
  Fn + backtick (`.esc`); arrows are Fn + `;` `,` `.` `/` (`.up .left .down .right`).
- Wi-Fi is already connected (if available) when `app_setup()` runs. Check
  `wifi_setup::isConnected()`; do not call `WiFi.disconnect()` or change the
  Wi-Fi mode.
- Keys `u` and `w` in the starter app open the update check and Wi-Fi setup.
  If you replace the starter app, keep a way to reach both
  (`updater::checkNow(true)` and `wifi_setup::reconfigure()`).

## Safety net (so you understand it, not so you change it)

- A new build starts "unconfirmed". It must reach `loop()` and keep looping for
  20 seconds. If it crashes, hangs, or resets first, the bootloader goes back
  to the previous build and the failed version is skipped by auto-update.
- Holding `r` while powering on reinstalls the newest release.
- Over USB, any build can always be flashed (hold G0 while powering on for
  download mode).

## Building

```
pio run                 # build
pio run -t upload       # flash over USB (only if a device is plugged in)
pio device monitor      # serial log
```

If you cannot build locally (no PlatformIO, or the network blocks its
downloads), push to a branch and open a PR: CI is the source of truth.
The firmware must stay under 3 MB (`firmware.bin`); CI fails above that.

## Versioning

Do not hand-edit version numbers. The version is the GitHub Actions run number,
injected as the `FW_VERSION` macro. `FW_REPO` is the `owner/repo` the device
updates from.
