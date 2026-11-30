# 0007. M5Launcher is the launcher; Sakura runs as its guest

- **Status:** Accepted
- **Date:** 2026-11-29

## Context

The original firmware did everything: features, updater and rollback in one
image with two fixed 3 MB slots. Every feature release shipped a new copy of
the updater, so any release could break updating. The owner also wanted to
run other people's firmwares and swap between them quickly.

The ESP32-S3 cannot run code from the SD card, so any firmware has to be in a
flash slot to run. M5Launcher already runs and swaps firmwares on this board,
using a custom bootloader: a power-on or a wake-up from deep sleep starts the
launcher (its "test" slot); any other restart starts the selected app. Its
code is MIT-licensed and on the same Arduino stack (ADR-0003).

## Decision

Use M5Launcher as the launcher, with our own small additions (`launcher/`).
The rest of the old firmware becomes Sakura, a guest app (`firmware/`) that
the launcher installs and starts. The launcher owns installing, updating and
rolling back Sakura (ADR-0009). Other firmwares can be installed and started
from the launcher's menu.

## Consequences

- A broken Sakura release cannot break the update path, which lives in the
  launcher and changes rarely.
- Switching the device off and on always reaches the launcher: that is the
  recovery path.
- Every boot passes through the launcher and then restarts into Sakura.
- The custom bootloader comes from a prebuilt Arduino package in
  `bmorcelli/myLibBuilder` (branch `launcher_keyboot`). It cannot be updated
  over the air, and it is not mirrored here yet.
- Flashing `launcher-full.bin` over USB erases NVS, so saved settings have
  to be set up again.

## Alternatives considered

- **Our own minimal launcher.** More work for a worse result; M5Launcher
  already has the bootloader trick, the installer and the menus.
- **A guest helper library (no custom bootloader).** Lets unmodified boards
  keep their bootloader, but every guest needs changes to find its way back.
- **Contribute our features to upstream instead.** Means waiting and aligning
  with upstream's goals, and upstream may not want agent-written changes.
  See ADR-0008.
