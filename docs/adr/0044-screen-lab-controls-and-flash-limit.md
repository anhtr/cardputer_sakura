# 0044. Screen Lab: the Labs' controls, and no fast flashing

- **Status:** Accepted
- **Date:** 2026-12-28
- **Amends:** ADR 0032 (how the app that uses the low-level backlight and panel functions works)

## Context

Screen Lab was the first of the Labs, with controls of its own: Space for the next page, Tab for help, Shift
for fine steps, no arrows. The owner asked for the same controls as in the other Labs, and for a help like
LED Lab's and Mic Lab's.

ADR 0043 limits LED Lab to 3 flashes in any second, because faster ones can trigger seizures. Screen Lab
had four ways past that, found in its code (nobody has looked at them on the device):

- Shift + q took the backlight PWM below 100 Hz, down to 1 Hz or as low as the timer goes. With a duty below
  full, the whole screen then flashes at that rate.
- Holding `-` or `[` ran the LED through its four colors 14 changes a second.
- Holding `0` or `p` with a dimmed backlight sent the LED its color 14 times a second. The LED lights up at
  each send and goes dark at the next gap in its power.
- Pressing a key that changes the whole screen (invert, display off, the backlight's mode, Del) over and over had no limit.

## Decision

- **The Labs' controls**: Tab for the next page, HELP as the last page, `?` for the help of the page on screen, arrows to
  pick and change, a tap for the smallest step and holding for big ones, `k` for the key beeps, LIMIT "on" when it
  protects. Space, which does a page's one action elsewhere, fades the backlight. The other letters stay.
- **Nothing in the app flashes more than 3 times a second**, the limit break included:
  the backlight PWM stays at 100 Hz or more; whatever changes the whole screen or the LED at once waits
  170 ms after the last such change and doesn't repeat while its key is held; with a dimmed
  backlight the LED is sent at most every 500 ms. `tests/test_screenlab_app.py` runs the real app and counts.
- **One file for each page**, loaded when it opens, and help texts read from the SD card, as in Mic Lab and LED Lab.

## Consequences

- PWM below 100 Hz can't be tried any more. It answered none of the questions in #37.
- A key pressed again within 170 ms only buzzes. That includes Del, the way out of a dark screen.
- The app uses about 91 KB at most instead of 117 (live, in a 32-bit build on a computer).
- Whoever knew the old keys has to learn four: Space, Tab, `k` and `m`.
- The log file's columns are the same, so old and new rows can be compared.
- **Not checked on hardware**: a refresh below 60 Hz (REFRESH and PORCH, down to about 28 Hz) may flicker. The panel
  holds its picture between refreshes, so this should be faint.

## Alternatives considered

- **The limit in the firmware** (`backlight.pwm()` refuses below 100 Hz): a low frequency at full duty is
  harmless, and ADR 0032 keeps such limits in the app.
- **Keeping the old keys beside the new ones**: Space and Tab can't mean both.
