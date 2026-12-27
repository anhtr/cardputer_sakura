# 0043. LED Lab: the LED's bit timing for apps, and no fast flashing

- **Status:** Accepted
- **Date:** 2026-12-27
- **Amends:** ADR 0023 (the LED is driven over a bus of ours), ADR 0024 (what an app does with a dim backlight)

## Context

The owner asked for the LED app to be as detailed as the other Labs and to look like them:
settings to tune, raw and interpreted readings, and a help that teaches.

**The hardware**, from M5Stack's [Stamp-S3A page](https://docs.m5stack.com/en/core/Stamp-S3A), its
schematic, and the LED's [datasheet, V1.3](https://static.chipdip.ru/lib/471/DOC047471401.pdf):

- One WS2812B-2020: a red, a green and a blue chip, 12 mA each at 255. Its data comes in on G21 and its
  output leads nowhere that the ESP32-S3 can read, so **nothing can be read back from it**.
- It runs on the 3.3 V that the backlight pin (G38) switches, with 10 uF beside it. The V1.3 datasheet asks for
  3.7 V; a later version (V6) allows 3.3 V. Which one is fitted is not known, so its real current and
  light may be lower than the datasheet's.
- A bit is a high and a low. The datasheet asks for 220 to 380 ns high for a 0, and 580 to 1000 ns for the
  other three times. M5Unified sends 300, 900, 900 and **300**. The last is out of that range, and the LED
  has always worked with it.

**Flashing.** Lights that flash 3 to 30 times a second can trigger seizures, 16 to 25 most of all
([Epilepsy Society](https://epilepsysociety.org.uk/node/3176)). The W3C's limit is three in any second
([WCAG 2.3.1](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html)). The LED app had a backlight slider.
Below full, the LED loses its color at each gap of the 256 Hz PWM, and the app sent it again
30 times a second: by the code, a flash 30 times a second. Nobody has looked at that on the device.

## Decision

- **`led.timing()`** sets the four times, 50 to 5000 ns in steps of 25, and is undone when the app
  exits, before the LED is turned off. It is in `firmware/src/app/led_lab.*`; the
  range and rounding are in `led_timing.h`, host-tested.
- **M5Unified's LED code over our own bus object.** M5Unified fixes the times when it sets its bus up
  and keeps the bus to itself. It does that at the first use of the LED, so the firmware puts a bus of its
  own in place just before. It is the same class, with a finer clock (40 MHz instead of 10). For apps
  that don't use `led.timing()` the LED gets the same signal as before.
- **LED Lab never flashes more than 3 times in any second.** The shortest round of each pattern is set so,
  and there is no way around it, the limit break included. While the backlight is below full, the
  color is sent at most twice a second. `tests/test_led_app.py` runs the real app and counts. `docs/APP_API.md`
  asks the same of every app.
- **The limit break** (as in the other Labs) opens values above 64, and bit times outside the datasheet's
  range. They belong together, because a wrong time can turn any color into full white.
- **Current and light are calculated** from the datasheet and the app says so. Its battery test turns the
  LED on and off for 43 s and compares the voltage. It gives the drop with its uncertainty, or says that it is
  too small to tell.
- **The folder stays `apps/led`**, so the app replaces the old one and keeps the saved color. The limit
  break, the backlight and the bit times are not saved.
- **One file for each page**, loaded when it opens, and help texts read from the SD card, as in Mic Lab.

## Consequences

- An app can make the LED misread its color. It can't harm it: every value from 0 to 255 is
  one the LED may be sent anyway.
- A pattern can't be faster than its limit even where that would be safe, for example with small changes.
- **Not checked on hardware:** changing the times while the LED is on, at which times the LED stops
  understanding, whether the battery test sees the drop of a few mV that is expected, and how white the
  calculated whites look.
- Firmware MINOR bump (0.25). On older firmware the app works without the times.

## Alternatives considered

- **A driver of our own**: full control, but it repeats code that works.
- **Changing M5Unified's bus after its first use**: it can't be reached, and a second one beside it would hold
  its hardware channel for good.
- **Patterns at any speed with a warning**: a warning doesn't help the person beside the owner.
- **Keeping the old slider as it was**: it shows the effect well, and may flash in the worst range.
