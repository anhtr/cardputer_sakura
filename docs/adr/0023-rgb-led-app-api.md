# 0023. RGB LED for apps: borrowed while the app runs, off on exit

- **Status:** Accepted
- **Date:** 2026-12-01

## Context

The Cardputer ADV has one WS2812 RGB LED on GPIO21, which M5Unified already
sets up as `M5.Led`. Nothing used it. Issue #28 asks for an app to control it
by hand; issue #27 asks for a status light driven by the firmware. Both need
to agree on who owns the LED at any moment.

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
- `apps/led` is the manual control app and doubles as the LED test.

## Consequences

- The status light (#27), when it lands, takes the LED back in `cleanup()`
  instead of turning it off, and stays out of the way while `s_ledUsed` is set.
  Only one owner writes at a time, so no lock is needed while both run on the
  main task.
- Full white at 255 draws tens of mA; apps can do that, as they can run the
  backlight at full. Accepted.
- Firmware MINOR bump (0.12); apps check `if led then` on older firmware.

## Alternatives considered

- **A pattern API in C++** (blink, breathe on a timer): smoother if Lua
  stalls, but more firmware for something Lua does fine at 30 frames a second.
  Can be added later without changing these two functions.
- **Leave the LED as the app left it**: an app that exits mid-blink would
  leave the LED lit with no way to turn it off but another app.
- **Start each app at full brightness**: `led.set(255, 255, 255)` would be
  painfully bright and drain the battery for apps that just want a hint of
  color.
