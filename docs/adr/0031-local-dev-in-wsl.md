# 0031. Local development in WSL; local firmware through the SD card

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

The owner develops on Windows. CI builds on Ubuntu with Python 3.12, `cc` and
PlatformIO, and the checks are bash scripts (`tools/check_apps.sh`,
`launcher/build.sh`). On Windows, git's `core.autocrlf` checked those scripts
and `launcher/patches/*.patch` out with CRLF, which breaks them, and there was
no C compiler, so the C++ host tests skipped silently.

The launcher owns `app0` at `0x10000` (`launcher/partitions.csv`). PlatformIO's
`upload` target writes `firmware.bin` to that same offset, so a USB upload
erases the launcher and with it the update and rollback path.

## Decision

- Builds and checks run in WSL Ubuntu, from a clone on the Linux filesystem.
  `tools/setup_wsl.sh` installs what CI uses. `docs/DEV_SETUP.md` is the guide.
- Windows is only for USB: the serial monitor and recovery flashing of
  `launcher-full.bin`. No usbipd.
- A local firmware build is installed from the SD card through the launcher,
  never with `pio run -t upload`. The repo's VS Code config has no upload task
  and advises against the PlatformIO IDE extension; `.claude/settings.json`
  denies upload and esptool commands to agents.
- `.gitattributes` makes every text file LF in every checkout.

## Consequences

- Local results match CI.
- Trying a firmware build on the device takes an SD card copy and a launcher
  install, slower than a USB upload but it exercises the real install path.
- The serial log is read from Windows, so the exception decoder (which needs
  the ELF in WSL) is not wired up.

## Alternatives considered

- **WSL with usbipd** for USB too: one toolchain, but the ESP32-S3's native USB
  re-enumerates on every reset and has to be attached again each time.
- **Native Windows** (MinGW + PlatformIO): differs from CI, and
  `launcher/build.sh` needs POSIX tools.
- **Dev container**: reproducible, but needs Docker Desktop, and USB still
  goes through Windows.
