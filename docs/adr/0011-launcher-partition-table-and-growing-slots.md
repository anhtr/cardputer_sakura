# 0011. Own partition table (1.75 MB launcher slot); Sakura's slot grows

- **Status:** Accepted
- **Date:** 2026-11-29

## Context

Upstream's 8 MB table gave the launcher 1.3 MB (about 7 KB spare), and the
launcher will grow with our additions and upstream updates. M5Launcher also
sizes each installed app's slot to its first image rounded up to 64 KB, so
Sakura had about 43 KB to grow before updates would be refused.

The ESP32 keeps a single copy of its partition table. Rewriting it means a
power loss during that write, a fraction of a second, leaves a device that
only USB can fix.

## Decision

- `launcher/partitions.csv` replaces upstream's table: NVS, otadata, the
  launcher slot `app0` at 1.75 MB (0x1C0000), and coredump moved to the end
  of flash. Everything between is one free block that the launcher hands out
  to Sakura and other firmwares. CI checks the launcher against `app0`'s size.
- When a Sakura update (or `good.bin`) no longer fits, the launcher rebuilds
  Sakura's slot at the image size plus 512 KB (or exactly the image's size if
  flash is tight), preferring free space away from the current slot. It
  writes and verifies the image first and rewrites the partition table last.
- The owner accepts the power-loss risk of those table rewrites for this
  device: it has a battery, so a power loss during that instant would
  practically have to be deliberate.

## Consequences

- About 450 KB of room for the launcher, and Sakura can grow without manual
  steps.
- Giving the launcher more room later means raising `app0`, then a USB flash
  of `launcher-full.bin` (which erases NVS) and reinstalling Sakura.
- The 512 KB of headroom keeps slot rewrites rare.

## Alternatives considered

- **1.5 MB launcher slot.** About 200 KB of room; upstream releases alone
  could use that up.
- **One large fixed Sakura slot made at first install.** Never rewrites the
  table during updates, but needs a padded first install and wastes space.
- **Keep upstream's table.** The launcher was already almost full.
