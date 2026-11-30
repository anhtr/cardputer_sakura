# 0013. Battery icon: phase and drain rate from a measured curve

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

The Cardputer ADV has no fuel gauge: the firmware can only read the battery
voltage (GPIO10, 100k/100k divider). The home screen icon turned that into a
percentage with a typical LiPo curve and showed a phase letter (H/M/L).

Issue #18 has a full run recorded on the device: charging on USB, then a
discharge from full until the device shut off, with Wi-Fi connected and the
Battery Logger app on screen (the app's log is in `tests/data/`). What it
showed:

- The discharge lasted 14.6 hours. The device kept running down to about
  2.92 V, well below the 3.30 V the old curve called empty.
- The voltage sits much lower than the typical curve. At half charge it read
  3.63 V, which the old curve showed as 14% (R² of the old curve against the
  run: 0.44). The icon turned red with 7.2 hours left.
- The shape still has the three parts the phases stand for: a slope from
  100% to 50% (8 to 12 mV per %), a flatter plateau from 50% to 25% (5 mV per
  %), then a cliff that steepens from about 15% (14 mV per %, 71 below 5%).

The owner cares less about an exact percentage than about a warning in time
to plug in, one that reflects what the device is running.

## Decision

- `percentFromMv()` in `firmware/src/app/battery_detect.h` uses a table fitted
  to that run (on a steady load, equal time means equal charge). It fits the
  run with R² 0.9998, at most 1.2 points off. That is the same data it was
  fitted to, so it says the table is fine-grained, not how true it is on
  other loads.
- Phases follow the measured curve: High above 50% (3.635 V), Mid from 50%
  to 15%, Low below 15% (3.425 V), about 2 hours left on the test's load.
- Drain rate: every minute, the minute's average voltage becomes a
  percentage, and the rate is the straight-line fit through the last 30 to
  60 minutes, in % of a full battery per hour. It is not known while
  charging, for 5 minutes after unplugging, and until 30 minutes of readings
  are in. When two minutes in a row are more than 1.5% off the fitted line (a
  load change makes the voltage sag or recover at once), the fit starts again
  from them. Levels: under 5 %/h low, 5 to 10 medium, over 10 high, with 0.5
  of hysteresis. The recorded run drained 6.8 %/h.
- The home screen shows no number. The icon (mockups in `docs/mockups/`)
  fits a 20x20 square: an upright battery filled with the phase color and
  its letter, and to its right one to three downward arrows for the drain
  level in fixed slots filled from the top, or three circles while the drain
  is not known. 'b' adds the voltage and the rate in small text.
- The battery log records the percentage, the rate and the level, so the
  thresholds can be tuned from real use.
- `tests/test_battery_detect.py` replays the recorded run, and a made-up
  load step, through the detector.

## Consequences

- The warning reflects what is running: a heavy app shows more arrows, after
  about half an hour.
- Circles show often after short sessions: after boot, unplugging and big
  load changes. The owner accepted that for now.
- The voltage depends on the load, so the phase can drop a step under a
  heavy load and come back when it ends. Everyday logs will show how much.
- The curve fits one cell at one age; as it ages the same voltage means less
  time left. A new Battery Logger run refits it.
- `sys.battery()` for apps and the launcher's own battery number are
  unchanged: both still use a straight line from 3.30 V to about 4.10 V.

## Alternatives considered

- **Show the percentage.** Tried first on this branch. Dropped: the number
  looks precise but depends on the load, and what matters is whether to plug
  in soon.
- **Time left in hours.** Depends on the load even more than the rate, and
  needs more room in the title bar.
- **Per-app drain rates from logs** (know the drain the moment an app
  starts). Needs days of everyday logs first; the log now has what it takes
  (activity, app version, wireless).
- **Correct for load (the cell's internal resistance).** Needs runs at
  different loads to fit.
