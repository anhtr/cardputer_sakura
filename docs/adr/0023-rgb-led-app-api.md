# 0023. RGB LED for apps: borrowed while the app runs, off on exit

- **Status:** Accepted; the rule that `screen.brightness()` is ignored while the LED is in use is superseded by ADR-0024
- **Date:** 2026-12-01

## Context

The Cardputer ADV has one WS2812 RGB LED on GPIO21, which M5Unified already
sets up as `M5.Led`. Nothing used it. Issue #28 asks for an app to control it
by hand; issue #27 asks for a status light driven by the firmware. Both need
to agree on who owns the LED at any moment.

The LED's power is not independent. On the ADV, GPIO38 drives the screen
backlight with PWM (256 Hz in M5GFX) and also switches the LED's power
(M5Stack's Cardputer-Adv pin table: G38 = DISP_BL and the RGB LED's PWR_EN).
Sakura leaves the backlight at M5GFX's default of 127, so the LED would be
powered about half of every 4 ms cycle. A WS2812 forgets its color when it
loses power, so it would flicker or show nothing. With the screen off (G0)
it has no power at all.

## Decision

- Apps get two functions, `led.set(r, g, b)` and `led.brightness(0..255)`, in
  `runtime/api.cpp`. Patterns (blink, breathe, rainbow) are done in Lua from
  `on_frame`; there is no pattern API.
- Each call updates the LED at once through `M5.Led`, on the main task only.
- **The app borrows the LED.** The firmware sends nothing to it until the app
  calls `led.*`. When the app exits (normally, by Fn+`, or with an error),
  `api::cleanup()` turns it off and resets the brightness to the app default.
  An app that never touched the LED leaves it alone.
- Every app starts at brightness 64, close to M5Unified's own default (63), so
  `led.set` alone gives a comfortable level and the same result in every app.
  M5Unified's curve is squared, so 64 is about 1/16 of full output.
- **The backlight is held at full while the app uses the LED.** The first
  `led.*` call sets it to 255 (100% duty, so the LED stays powered);
  `screen.brightness()` is ignored from then on; `cleanup()` turns the LED off
  first, while it still has power, then puts the backlight back to the level
  from before the app started.
- The screen-off mode (G0) still cuts the LED's power. Apps are told to call
  `led.set()` every frame (or again after the screen is back) so the color
  comes back with it.
- `apps/led` is the manual control app and doubles as the LED test.

## Consequences

- The status light (#27), when it lands, takes the LED back in `cleanup()`
  instead of turning it off, and stays out of the way while `s_ledUsed` is set.
  Only one owner writes at a time, so no lock is needed while both run on the
  main task.
- Full white at 255 draws tens of mA; apps can do that, as they can run the
  backlight at full. Accepted.
- An app that uses the LED also runs the backlight at full, so it costs more
  battery than the LED alone, and it cannot dim its screen. Accepted: there is
  no other way to keep the LED powered.
- The status light (#27) has the same limit: it can only show while the
  backlight is at full, so it would have to hold the backlight up too, or
  show only while an app or the home screen runs at full brightness.
- Firmware MINOR bump (0.12); apps check `if led then` on older firmware.

## Alternatives considered

- **Leave the backlight alone and re-send the color every frame**: the PWM
  cuts power about 256 times a second, much faster than 30 frames, so the LED
  would still be dark most of the time and flicker.
- **Document it and let each app raise the backlight**: every LED app would
  need to know about the wiring, and `screen.brightness()` would still be
  able to break the LED.

- **A pattern API in C++** (blink, breathe on a timer): smoother if Lua
  stalls, but more firmware for something Lua does fine at 30 frames a second.
  Can be added later without changing these two functions.
- **Leave the LED as the app left it**: an app that exits mid-blink would
  leave the LED lit with no way to turn it off but another app.
- **Start each app at full brightness**: `led.set(255, 255, 255)` would be
  painfully bright and drain the battery for apps that just want a hint of
  color.
