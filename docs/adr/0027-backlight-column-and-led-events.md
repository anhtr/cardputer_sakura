# 0027. Backlight in the device log; LED on/off in the event log

- **Status:** Accepted
- **Date:** 2026-12-02
- **Amends:** ADR 0021 (adds LED events), ADR 0022 (adds a column)

## Context

The first synced logs suggest the screen is the biggest single use of the
battery (an hour mostly in the LED app drained about 2%/h, against 4.3 to
4.8%/h on the home screen), but the device log did not record the
backlight, so this could not be measured. The event log records each
backlight change (`brightness`, `screen_on`, `screen_off`), but working out
the level for a minute row from events is error-prone. ADR 0021 left the LED
out until it was a feature; it now is (ADR 0023).

## Decision

- **`backlight_avg`**, a new last column of the device log: the backlight
  level actually lit, 0 to 255, averaged over the minute (0 while the screen
  is off). Sampled every 10 ms with the heap. `screen_off::litLevel()` gives
  the level safely to the battery task. The column is added at the end, so
  every earlier column keeps its position; each file is one boot, so the
  header always matches its rows.
- **`led_on` / `led_off`** in the event log, from the LED API (`api.cpp`),
  when what the app asked for goes from dark to lit or back (any color above
  0 and brightness above 0). `led_on` has the color and brightness it came on
  with (`#rrggbb 64`). Color changes while lit are not logged: an app may
  change the color every frame. The LED switched off as an app exits logs
  `led_off`.
- These are what the firmware commands. With the screen off the LED has no
  power (ADR 0023), whatever was asked; the event log has `screen_off` for
  that.

## Consequences

- Drain can be compared against backlight level directly from the device
  log.
- 8 more bytes of state per minute; one atomic read every 10 ms.
- Tools reading the device log by column name keep working; old files simply
  lack the column.

## Alternatives considered

- **The level at the moment the row is written.** Simpler, but a minute with
  the screen off for 50 s would show the full level.
- **Log every LED color change.** Floods the 12-entry event queue when an app
  animates the LED.
