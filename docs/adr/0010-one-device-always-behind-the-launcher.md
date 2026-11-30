# 0010. One device, always behind the launcher; no standalone mode

- **Status:** Accepted
- **Date:** 2026-11-29

## Context

During the move to the launcher, Sakura kept a standalone mode (self-update
on the old two-slot layout, bootloader rollback, "hold r" recovery) as a USB
fallback. The project has exactly one device, the owner's Cardputer ADV, and
it will stay that way. Once the launcher had passed a normal update, a
crashing build and a power loss on the device, the fallback was dead weight.

## Decision

- Sakura always runs under the launcher. Its updater only stages updates on
  the SD card; its boot guard only does the 20 s confirm and the way back.
- If Sakura finds no launcher, it shows an error screen and stops.
- No backward-compatibility code: no other layouts, older devices, or running
  without the launcher. `CLAUDE.md` says so for agents.
- Releases ship `firmware.bin`, `launcher.bin`, `launcher-full.bin`,
  `apps.pak` and `version.txt`; `firmware-full.bin` and
  `firmware/partitions.csv` are gone.

## Consequences

- Less code in the protected update path, and one way things work.
- Recovery is the launcher (power off and on), or a USB flash of
  `launcher-full.bin` followed by installing `firmware.bin` from the SD card.
- Supporting a second device or layout would need a new decision.

## Alternatives considered

- **Keep standalone mode.** More code to maintain and test for a case that
  does not exist.
