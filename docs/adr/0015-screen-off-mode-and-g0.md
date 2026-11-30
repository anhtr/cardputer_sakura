# 0015. Screen-off mode, separate from G0, hooked into both main loops

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

G0 (GPIO0, next to the power switch) is unused after boot. Issue #5 set its
mapping: single click turns the screen off; double click (#23), hold (#24)
and hold + key (#25) come later. The owner wants each action to be a module of
its own that other code can call, with G0 only one way to invoke it.

While the screen is off the keyboard must not drive the app (pocket presses),
any key or G0 must wake it, presses in the first second after turning it off
must do nothing, presses in the first second after it wakes must do nothing
too (impatient repeat clicks), and an app must be able to keep some keys working with the
screen off.

M5Unified reads G0 as `M5.BtnA` inside `M5Cardputer.update()`, which is called
from `main.cpp`'s `loop()` (home screen), the app runner in `lua_host.cpp`,
and the system screens (`ui.cpp`, `wifi_setup.cpp`, `updater.cpp`). All of
them are protected.

## Decision

- **Three modules**, all in `firmware/src/app/` (unprotected):
  - `screen_off.*`: the feature. `enter()`, `leave()`, `toggle()`, the
    allowed-keys list, brightness. Its rules are in `screen_off_logic.h`
    with no hardware calls, tested on the host (`tests/test_screen_off.py`).
  - `g0_button.*`: bindings only (single click -> `screen_off::enter()`).
  - `sys_input.*`: the hook. Runs screen-off mode, then the G0 bindings if
    G0 is free, and says whether the app may read keys this loop.
- **Protected edits:** `main.cpp` and `lua_host.cpp` call `sys_input::tick()`
  right after `M5Cardputer.update()`, and `lua_host.cpp` skips key events when
  `sys_input::keysForApp()` is false. The system screens read keys through a
  new `ui::pollKey()` (`ui.cpp`), which does the same in one place; the loops
  in `ui.cpp`, `wifi_setup.cpp` and `updater.cpp` call it instead of
  `M5Cardputer.update()`. So the same rules hold on every screen, and later G0
  actions need no more protected edits.
- **Off** = panel sleep plus backlight off (`M5.Display.sleep()`). The app keeps
  running and drawing; waking shows the latest frame.
- **Input while off:** no keys reach the app or the home screen (`on_key` not
  called, `keys.down()` false). After a 1 s embargo, a new key press or a G0
  press wakes the screen. The waking press is swallowed: keys stay hidden until
  all are released, and G0 bindings wait until its click is decided, so the
  wake press can't turn the screen off again. For 1 s after waking, every
  press is swallowed the same way: the user should look at the screen before
  the next press counts.
- **Allowed keys:** `screen.off_keys({...})` (C++: `screen_off::allowKey()`)
  lists keys that reach the app with the screen off and don't wake it.
  Cleared when the app exits. No app uses it yet.
- `screen.brightness()` and the brightness restore on app exit go through
  `screen_off::setBrightness()`, which keeps the level for wake-up while off.

## Consequences

- The screen off saves backlight and panel power only; the CPU, Wi-Fi and the
  app keep running, so it is not a power-off (#4 is).
- Code that sets `M5.Display.setBrightness()` directly while off lights a
  sleeping panel. Only `api.cpp` sets brightness, through `screen_off`.
- A system screen that appears while the screen is off (a background update
  countdown, an app's error screen) stays dark until a key or G0 wakes it, and
  that press is swallowed, so it can't postpone the update or dismiss the error
  unseen. An automatic update can still install with the screen off if nobody
  touches the device; the launcher then lights the screen.
- The update prompt and the Wi-Fi picker now read keys through the hook. A bug
  in it could make them miss keys, so test the update flow on the device after
  changing `screen_off_logic.h`.
- `firmware/src/system/` now depends on `firmware/src/app/sys_input.h`.
- An allowed key is matched by the physical key: allowing `"up"` also passes
  plain `;`, the key it is printed on.

## Alternatives considered

- A background task polling GPIO0: no protected edits, but a second button
  reader beside M5Unified, drawing from another task would race the main loop,
  and it can't hold keys back from the app.
- Clearing the keyboard state from the hook so the app sees nothing: it would
  depend on M5Cardputer internals (`isChange()` keeps hidden state).
- Leaving the system screens out of the hook (the first version of this PR):
  fewer protected edits, but a key pressed to wake the screen went to the
  hidden screen instead (postponing an update, dismissing an error unseen),
  and G0 behaved differently there.
- Lighting the screen whenever a system screen appears: one line in
  `ui::screen()`, but an update found in a pocket would light the screen.
