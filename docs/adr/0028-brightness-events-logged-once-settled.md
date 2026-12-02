# 0028. Brightness events logged once the level settles

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

ADR 0021 logs a `brightness` event each time the backlight level changes
while the screen is on. The LED app has a brightness slider that steps the
level while a key is held. In the device's event log of boot 14
(2026-12-01), the slider wrote 220 `brightness` rows, 211 of them within
two minutes: most of that day's 21 KB events file, and close to filling the
12-entry event queue. The rows add nothing: only where the level ended up
matters, and the device log's `backlight_avg` column (ADR 0027) already
records how bright the screen was each minute.

## Decision

- A backlight change is logged once the level has stayed the same for 1 s
  (`kSettleMs`), with the level it settled at. Holding the slider gives one
  row.
- A level that never settles (an app animating the backlight) is still
  logged every 10 s (`kMaxHoldMs`) while it keeps changing.
- If the level ends where the run of changes started, nothing is logged.
- When the screen turns off with a change still waiting, it is logged first,
  so `brightness` stays ahead of `screen_off`.
- The rule is in `firmware/src/app/brightness_log.h` with no hardware calls;
  `tests/test_brightness_log.py` runs it on the host. `screen_off.cpp` feeds
  it from `setBrightness()` and asks once a loop from `tick()`.

This replaces the "every change" part of the `brightness` entry in ADR 0021;
the rest of ADR 0021 stands.

## Consequences

- At most one `brightness` row per second of settled changes, and one per
  10 s while the level keeps moving.
- The row's time is up to 1 s after the last step (10 s in the animating
  case). The backlight itself changes at once; only the log waits.
- A change made less than 1 s before a reboot or power-off is not logged.
- 16 bytes more static RAM.

## Alternatives considered

- **Drop the `brightness` event.** `backlight_avg` covers the battery
  question, but loses when the user changed the level.
- **Rate limit (at most one row per N seconds, the first change logged).**
  Logs a level the slider only passed through; the final level could wait N
  seconds or never be logged.
- **Fix it in the LED app** (call `screen.brightness()` only on key release).
  Fixes one app; any other app with a slider floods the log again.
