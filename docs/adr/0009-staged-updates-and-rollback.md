# 0009. Firmware updates are staged on the SD card; the launcher installs and rolls back

- **Status:** Accepted (tested on the device: a normal update, a crashing
  build rolled back to `good.bin`, a power loss mid-install)
- **Date:** 2026-11-29

## Context

Sakura cannot overwrite itself while it runs. Installing or updating Sakura
must always be safe: a broken download, a crashing build or a power loss must
never leave the device without a working build.

## Decision

1. Sakura downloads `firmware.bin` to `/sakura/update.bin`, records its size
   and SHA-256 in `update.txt` and NVS (namespace `sakura`), and returns to the
   launcher with a short deep sleep.
2. Before erasing anything, the launcher checks the file: size, ESP32-S3 app
   image header, and SHA-256. It writes the image with the first sector last,
   verifies it, and boots it. A power loss mid-write leaves a slot the
   bootloader refuses; the next power-on retries from the SD card.
3. A new build is unconfirmed until it has run 20 s (`boot_guard`). If it
   crashes or hangs first, it returns to the launcher, which reinstalls
   `/sakura/good.bin`, the last build that confirmed itself, and marks the
   failed build so auto-update skips it.
4. The launcher and Sakura share a contract of NVS keys and SD files,
   documented in `launcher/README.md` and checked by
   `tests/test_launcher_contract.py`.

## Consequences

- The device never runs a half-written or unverified Sakura image.
- Rollback needs `good.bin` on the SD card; the first automatic update after
  a manual install creates it.
- Updates need the SD card and some free space on it.
- The handoff relies on the launcher's bootloader rule and on the Launcher
  settings "DeepSleep starts Launcher" (on) and "GPIO on boot starts
  Launcher" (off); Sakura checks them and asks for a power-off and on if they
  would block it.

## Alternatives considered

- **Sakura writing its own slot.** Impossible while it runs, and it would keep
  the update path inside the part that changes most.
- **Downloading straight into Sakura's slot from the launcher.** Possible,
  but the SD copy also gives a retry source after a power loss and a place for
  `good.bin`.
- **Bootloader rollback (ESP-IDF pending-verify state).** M5Launcher marks
  installed apps without that state, so rollback would not reach the right
  build.
