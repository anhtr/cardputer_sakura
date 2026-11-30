# 0013. Battery percentage from this device's measured discharge curve

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

The Cardputer ADV has no fuel gauge: the firmware can only read the battery
voltage (GPIO10, 100k/100k divider). The home screen icon turned that into a
percentage with a typical LiPo curve, and because that curve was a guess it
showed a phase letter (H/M/L) instead of a number.

Issue #18 has a full run recorded on the device: charging on USB, then a
discharge from full until the device shut off, with Wi-Fi connected and the
Battery Logger app on screen (both `log.csv` from the firmware and `log4.csv`
from the app; the app's log is in `tests/data/`). What it showed:

- The discharge lasted 14.6 hours. The device kept running down to about
  2.92 V, well below the 3.30 V the old curve called empty.
- The voltage sits much lower than the typical curve. At half charge it read
  3.63 V, which the old curve showed as 14%. The icon turned red (Low, under
  3.65 V) with 7.2 hours left and spent half the run there.
- The flattest part is from 50% to 25% (3.63 V to 3.51 V, about 5 mV per
  percent). Below 10% (3.36 V) the voltage falls faster and faster.
- Resting at full, just after unplugging, it reads about 4.12 V. While
  charging it reads up to 4.17 V.

## Decision

- `percentFromMv()` in `firmware/src/app/battery_detect.h` uses a table fitted
  to that run: on a steady load equal time means equal charge, so the share of
  the run still to go is the charge left. It fits the run to within about 1%.
  0% is about 4 minutes before shutoff; 100% is 4.115 V.
- The phases follow the measured curve: High above 50% (3.635 V), Mid from
  50% to 15%, Low below 15% (3.425 V), about 2 hours left on the test's load.
- The home screen shows the percentage next to the icon, colored by phase.
  It only moves once it is 2 points from the one shown, so it does not flick
  between two numbers.
- `tests/test_battery_detect.py` replays the recorded run through the
  detector and checks the percentage, the phases and the charging guess.

## Consequences

- The number means something now, on a load like the test's.
- The voltage depends on the load. Under a heavier load (a busy app, Wi-Fi
  transfers) it reads lower than the table expects, so the percentage reads
  low and recovers when the load ends; under a lighter one (Wi-Fi off) it
  reads a little high. A second run with Wi-Fi off would show how much.
- The curve fits one cell at one age. As the battery ages, the same voltage
  will mean less time left. A new run with the Battery Logger app refits it.
- `sys.battery()` for apps is unchanged: it still uses M5Unified's straight
  line from 3.30 V to 4.15 V, because apps depend on existing functions.

## Alternatives considered

- **Keep the typical curve and the H/M/L letters.** Rejected: the data shows
  the curve is wrong by up to 38 points on this device.
- **Show the time left instead of a percentage.** More useful, but it depends
  on the load even more than the percentage does. Possible later.
- **Correct for load (estimate the cell's internal resistance).** Would make
  the number steadier under changing loads, but needs runs at different
  loads to fit. Not worth it before seeing how big the effect is.
