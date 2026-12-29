# 0048. Screen Lab: the LED test changes only the duty, and asks with Y and N

- **Status:** Accepted
- **Date:** 2026-12-28
- **Amends:** ADR 0045 (the LED page)

## Context

The owner ran the LED test of ADR 0045 on the device (boot 70, 34 answers). It gave no usable answer to #37:

- Six answers were about a light that never changed. The chip refused 156,250 Hz at 9 bits, the page ignored that, and the
  backlight stayed steady on. That setting needs exactly 80 MHz. For 64,000 Hz the timer reported 63,898 Hz, which fits
  a 40 MHz clock and not an 80 MHz one, and 156,250 Hz at 8 bits (40 MHz) has worked. So the limit is 40 MHz.
- The other 28 disagree with each other: the same cell was both kept and lost, and gaps of 198 us were kept while
  gaps of 63 us were lost.

Each cell went from steady on to PWM. For that the firmware detaches the pin and attaches it again
(`backlight_lab.cpp`), which may cut the LED's power for a moment that has nothing to do with the cell. That this caused
the mixed answers is **inferred**, not measured.

The owner also found left and right confusing as "no" and "yes".

## Decision

- **Only the duty changes after the LED is red.** A cell first runs its own frequency at full duty (60 ms), then sends red
  (160 ms), then lowers the duty (180 ms). The pin stays attached. 400 ms at least, which keeps the flash limit.
- **8 bits, not 9**, so that 156 kHz works.
- **A cell that the chip refuses is not asked about.** It shows a "-".
- **Y and N answer**, and the screen shows them. The arrows only move between cells. With no test running they pick the cell
  that Space asks, so one answer can be corrected.
- **The page says when the answers don't add up**, that is, when a longer gap was kept than one that was lost.
- **The limit is 40 MHz** in the app, the simulator and `docs/APP_API.md`.
- **The log starts a second file** (`log_b<boot>_2.csv`) when the one of this boot has other columns, as happens when the
  app is updated without a restart.

## Consequences

- `log_b70.csv` stays as it is: its header is from version 0.2 and has three columns fewer than the rows of 0.4.
- **Not checked on hardware:** whether the answers agree now. If they don't, something besides the gap matters.
- The firmware's own error text still says 80 MHz. It is left for the next firmware change, so that this one updates only the app.

## Alternatives considered

- **Asking each cell several times**: hides a fault in the test behind an average. Worth adding if the answers still disagree.
