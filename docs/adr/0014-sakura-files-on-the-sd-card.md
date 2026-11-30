# 0014. Files Sakura makes go under /files_sakura, never with a reused name

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

The owner wants to sync what the device records (logs, app data) to other
places and merge it without losing anything. Before this, files Sakura made
were spread out and reused names: the battery log was one `/battery/log.csv`
that grew forever, the Battery Logger restarted at `log1.csv` on every card,
and app data sat in `/apps/<app>/` next to the app's code, which app sync
replaces.

The boot count, used to tell boots apart, lived only in flash, so a reflash
that erased flash would start it again at 1 and names built from it would
repeat.

## Decision

- Everything Sakura makes goes under `/files_sakura` on the SD card:
  - `/files_sakura/logs/boot_count.txt`: the boot counter.
  - `/files_sakura/logs/battery/log_fwbattery_<boot>[-<UTC date>].csv`: the
    firmware's battery log, one file per boot. The date is there when the
    clock was set before the first row.
  - `/files_sakura/apps/<app>/`: each app's data (what `storage.*` reads and
    writes).
- No file name is ever made twice. Files made over and over carry the boot
  number (5 digits, zero-padded). Before making one, the firmware checks the
  name is free and otherwise adds `_2`, `_3`, and so on
  (`sakura_files::freshName`).
- The boot number only goes up. It is kept both in flash and on the card;
  each boot takes the larger of the two, adds one and writes both. A boot
  with no card checks the card the first time one is there, before naming
  any file with the number. Apps get it as `sys.boot`.
- App data saved by older firmware next to the code is moved to the data
  folder the first time the app reads, writes or checks it. Code files are
  never moved.
- Not under `/files_sakura`: `/apps` (app code, a copy of GitHub, replaced by
  app sync) and `/sakura` (firmware files shared with the launcher; their
  names are part of the launcher contract, ADR 0009).

## Consequences

- `/files_sakura` can be copied off the card and merged with earlier copies
  without overwriting anything.
- App data no longer sits where app sync writes, so a re-download cannot
  touch it.
- Old files are left where they were: `/battery/log.csv`, and Battery Logger
  runs in `/apps/batlog/` (it never reads them again, so they are not moved).
  They can be moved or deleted by hand.
- Apps that write files over and over must follow the rule themselves (use
  `sys.boot` in the name); the firmware cannot check what a name means.
- The rule is "per card". Two cards used in the same device can both have,
  say, a boot 42 log, if one was out while the other recorded. Unlikely with
  one device and one card.

## Alternatives considered

- **Timestamps in every name.** There is no clock chip: the time is only
  known once Wi-Fi has set it, so it cannot be relied on alone.
- **A random ID per file.** Unique, but names no longer sort in order and a
  person cannot read them.
- **Keep app data next to the code.** Simpler, but app sync writes there and
  it mixes GitHub copies with data made on the device.
