# 0049. Wi-Fi Lab: one start runs every battery test several times, with the screen off

- **Status:** Accepted
- **Date:** 2026-12-28
- **Amends:** ADR 0046 (how the POWER page tests)

## Context

POWER ran one test at a time, once, with the screen on. On the device (2026-12-28, on battery) it told the big effects from nothing: 13.0 mV for no
power save instead of `min`, 16.2 mV for pinging without a break. The small ones stayed open: 20 dBm instead of 2 gave -0.5 and -1.1 mV
in two runs. The owner asked for several tries that are averaged, each of them saved, all tests from one start, and nothing switched on
that the test doesn't need.

## Decision

- **One start runs all five tests in rounds**, 3, 5 (the default) or 10 of them. Each round begins with another test, so that no
  test always follows the same one, and a slow change of the battery spreads over all of them.
- **Off during the run**: the backlight, the panel (asleep), the motion sensor and the LoRa radio (which idles from power-on until it is told to sleep).
  Nothing is drawn. The processor runs at 80 MHz, the lowest that Wi-Fi works with. The app puts all of it back at the end, and the firmware does when
  the app exits.
- **Any key stops it** and does nothing else, since the screen can't show what a key would do. A beep says when it is done.
- **Quieter readings**: 3 s of warning and 15 s of rest first, and each half is read from 1.3 s on (it was 0.4 s), because the firmware writes a changed
  radio setting to the SD card 1 s after the change. A half takes 3.3 s, a run of 5 about 24 minutes.
- **The page shows the average of the tries and its 95% margin** (Student's t, from how far the tries are apart), and the tries of the
  picked test. An effect counts only if it is larger than the margin. Before, it was one standard error from a single try, and that was too
  sure: the margin inside a try misses what changes from one try to the next.
- **Log**: a `power_test` row for each try, as soon as it is done, and a `power_avg` row for each average, also when the run was stopped. Three
  new columns at the end: `run`, `try` and `tries`. `drop_err_mv` stays one standard error.
- **A lost link** starts the try again. After the second time that test is left out for the rest of the run (2 dBm may not reach the router).

## Consequences

- The numbers are not to be compared one by one with those from before: processor, screen and margin differ.
- What is on in both halves cancels out, so the switched-off parts change the noise more than the result.
- **Still on**: the GPS receiver on a LoRa cap, which has no switch (the help says to take the cap off first), the keyboard, the SD card, and
  the firmware's battery reading and minute log.
- **Not checked on hardware**: how much narrower the margins get.

## Alternatives considered

- **Light sleep between readings**: not possible with Wi-Fi on (ADR 0033).
- **All tries of one test in a row**: simpler, but the battery's state would differ from test to test.
- **The firmware's own screen-off** (G0): an app can't start it, and it keeps the keys from the app.
