# 0045. Screen Lab: tests for the LED and the battery

- **Status:** Accepted
- **Date:** 2026-12-28
- **Amends:** ADR 0044 (the log gets three more columns)

## Context

Issue #37 asks at which backlight frequency and duty the LED keeps its color, and what each setting costs the battery.
Screen Lab had the settings to find out, but every step was done and written down by hand. The owner asked for a page
for each, and for more test pictures and a page that draws the settings over time.

## Decision

- **LED page: the user is the sensor.** The LED never answers, so the app sets up one of 30 cells (six frequencies by five duties),
  sends the LED red once at full light, changes the light, and asks. After a "no" the lower duties of that
  frequency are marked as lost but not asked, because their gaps are longer. They are drawn differently, and can be asked.
- **POWER page: LED Lab's battery test** (17 halves of 2.5 s, each compared with its neighbors) for the
  backlight, the refresh, idle, sleep, and sending pictures. The LED is off during a test.
- **Tests borrow the settings.** `stash()` and `unstash()` in `main.lua` put everything back, however the test ends:
  done, stopped, Del, Tab or leaving the app. While one runs, no setting can change.
- **The flash limit of ADR 0044 holds in both.** An LED cell takes at least 360 ms before it can be answered.
- **WAVE calculates** the panel's refresh from the datasheet's formula and shows the measured one beside it.
- **Log:** `test`, `drop_mv` and `drop_err_mv` are added at the end, so older files read the same.
  LED answers are rows with `why` = `led_kept` or `led_lost`.

## Consequences

- The answer to #37 comes from one run of a few minutes, and is in the synced log.
- The voltage drop is not a current. It says which setting costs more, not how many mA.
- **Not checked on hardware:** whether the LED survives any gap at all, and whether the smaller effects (refresh, idle, sending)
  are larger than the battery reading's jumps. If not, the page says "too small to tell".

## Alternatives considered

- **Asking all 30 cells**: twice as many answers for the same limit.
- **Finding the LED's limit by halving the gap**: fewer questions, but it assumes that only the gap matters,
  not the frequency. The table shows whether that is so.
