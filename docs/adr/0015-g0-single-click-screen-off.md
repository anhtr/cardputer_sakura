# 0015. G0 single click turns the screen off, hooked into both main loops

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

G0 (GPIO0, next to the power switch) is unused after boot. Issue #5 set its
mapping: single click turns the screen off and on with no change to what is
running; double click (#23), hold (#24) and hold + key (#25) come later.

M5Unified already reads G0 as `M5.BtnA` inside `M5Cardputer.update()`, but
that is called from several loops: `main.cpp`'s `loop()` (home screen), the
app runner in `lua_host.cpp`, and the short system screens (Wi-Fi, update
prompts). The first two are protected.

## Decision

- All G0 logic lives in `firmware/src/app/g0_button.*` (unprotected). The
  protected files only call `g0_button::tick()` right after
  `M5Cardputer.update()` in `main.cpp`'s `loop()` and in the app runner. The
  later G0 actions go into `g0_button.cpp` without touching protected files.
- System screens don't call it; G0 does nothing there.
- "Screen off" (`firmware/src/app/screen_power.*`) is the panel's sleep mode
  plus backlight off (`M5.Display.sleep()`), not just brightness 0. Drawing
  still reaches the panel's memory, so waking shows the latest frame.
- Keys still reach the app or the home screen while the screen is off.
- `screen.brightness()` and the brightness restore when an app exits go
  through `screen_power::setBrightness()`, which only remembers the level
  while the screen is off.
- Single click uses `wasSingleClicked()`, so it fires about 0.3 s after the
  release and never together with the future double click.

## Consequences

- Turning the screen off saves the backlight and panel power; the CPU, Wi-Fi
  and the app keep running, so it is not a power-off (#4 is).
- Code that calls `M5.Display.setBrightness()` directly while the screen is
  off lights the backlight on a sleeping panel. Only `api.cpp` sets the
  brightness today, and it uses `screen_power`.
- A system screen (an update prompt, an error) that appears while the screen
  is off stays invisible until G0 is clicked again.
- Keys pressed while the screen is off act blindly on what is running.

## Alternatives considered

- A background task polling GPIO0 and switching only the backlight: no
  protected edits, but a second button reader beside M5Unified that #23-#25
  could not share, drawing from another task would race the main one, and the
  panel would stay awake.
- Calling the hook from every `M5Cardputer.update()` (system screens too):
  more protected edits for screens that last seconds.
