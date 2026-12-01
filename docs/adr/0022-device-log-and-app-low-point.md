# 0022. Device log (was the battery log) and each app's heap low point

- **Status:** Accepted
- **Date:** 2026-12-01

## Context

The battery log (ADR 0013) gained heap columns in ADR 0020 and became the
record of everything the firmware measures each minute: battery, heap,
radios, USB host, activity. Its name, its Settings switch and its folder still
said "battery", which hid that it also logs RAM. Its code lived in
`battery.cpp`, mixed with the battery monitor.

A row a minute also cannot say how low the heap went while one app ran, which
is what sizing the reserves in `memory_policy.h` needs per app.

## Decision

- **Renamed to the device log**: one row a minute with every measurement taken
  over time. New measurements get a column there, not a log of their own.
  - Settings: "Device log: on/off".
  - Files: `/files_sakura/logs/device/log_device_<boot>[-<UTC date>].csv`.
    Old files in `/files_sakura/logs/battery/` are left where they are.
  - The columns are unchanged.
  - The switch keeps its flash key (`battery` / `log`), so the setting stays
    as it was across the update.
- **Its own module**, `app/device_log.cpp`: the switch, the activity, the
  minute's heap and USB samples, and the row. `battery.cpp` only reads the
  battery. Its task still drives everything every 10 ms (no new task):
  `device_log::sample()` each pass and `device_log::writeMinute()` with the
  minute's battery numbers.
- **App low point**: while the activity starts with `app:`, `sample()` keeps
  the lowest free internal heap and the smallest largest-free-block. When the
  activity changes, the event log (ADR 0021) gets
  `app_exit,heap_min=<bytes> largest_min=<bytes>` just before the `activity`
  row, so its activity column still names the app. `memtest` runs from the
  memory report count too.
- **Measure only what will be written**: with both logs off, `sample()` reads
  nothing. The minute's heap low and USB host are sampled only with the device
  log on; the app low point (and its largest-block read) only with the event
  log on; the USB host check while either is on (its events need the event
  log, its column the device log).

## Consequences

- About 0.5 KB more firmware and 16 bytes of RAM.
- `app_exit` only appears with the event log on, like every event.
- Sampling every 10 ms misses dips shorter than that (for example inside one
  HTTPS handshake). The memory report's heap monitor (ADR 0020) catches those
  but works for one caller at a time, so it is not used here.
- The gating saves CPU time, not noticeable battery: the task wakes every
  10 ms for the battery anyway and the CPU never sleeps. A log turned on part
  way through a minute or an app covers only the time since.
- A file's folder now depends on the firmware version that wrote it: logs from
  before this change are in `logs/battery/`, later ones in `logs/device/`.

## Alternatives considered

- **A separate RAM log:** a second file, switch and SD write each minute,
  with the activity columns copied over, for numbers the existing row already
  has. Rejected.
- **Only renaming the Settings label:** cheaper, but the code and the files
  would keep saying "battery".
- **Moving old log files to the new folder:** risks the card's only copy for
  a cosmetic gain; they are still found by boot number.
- **The app low point as a device log column:** the row is per minute, the
  low point is per app run; an event is the right shape.
