# 0030. `led_off` logged once the LED stays dark

- **Status:** Accepted
- **Date:** 2026-12-02
- **Amends:** ADR 0027 (when `led_off` is logged)

## Context

ADR 0027 logs `led_on` and `led_off` each time what an app asks for goes
from dark to lit or back. The LED app's patterns go dark on purpose: "blink"
every 500 ms, "breathe" for about 170 ms at the bottom of each 3 s cycle. In
the event log of boot 19 (2026-12-02), about 12 s of blinking wrote 24 rows;
an hour would be about 7,200, and the 12-entry event queue would be close to
full the whole time. This is the same kind of flood ADR 0028 fixed for
`brightness`.

## Decision

- `led_on` is still logged at once, with the color and brightness it came on
  with, when the LED goes from dark to lit.
- `led_off` is logged only once the LED has stayed dark for 1 s
  (`kSettleMs`). A blinking or breathing LED is one `led_on` row until it
  stops. The row is written when the second is up, so its time is 1 s after
  the LED went dark.
- When the app exits, a `led_off` still waiting is logged at once (as before,
  the LED is switched off on exit).
- The rule is in `firmware/src/runtime/led_log.h` with no hardware calls;
  `tests/test_led_log.py` runs it on the host. `api.cpp` feeds it from
  `led.set` and `led.brightness`, and `api::tick()`, called once a loop from
  `sys_input::tick()`, writes the waiting `led_off`.

## Consequences

- Two rows per use of the LED (`led_on`, then `led_off`) for any pattern
  whose dark moments are shorter than 1 s, such as blink and breathe.
- A pattern that is dark for 1 s or more (a slow blink) still logs each
  cycle, at most one pair a second. No current app does that.
- `led_off` times are 1 s late. The event log's times are already only as
  good as the 10 ms the battery task takes to write them; 1 s does not matter
  next to one-minute device log rows.
- `api::tick()` runs on the main loop, like every led.* call, so the state
  needs no lock. While an app blocks in `net.get` or `sys.sleep` the tick
  does not run, and `led_off` is written when it next does.
- Apps see no change: led.* behaves as before.

## Alternatives considered

- **The ADR 0028 rule as it is** (log the state once it has held 1 s, and
  every 10 s while it keeps changing): a blink never holds, so every 10 s it
  would log whatever state it was in that moment, sometimes `led_off` in the
  middle of blinking.
- **Logging the pattern instead:** the firmware does not know the pattern,
  only the colors an app sends, and the owner's rule is to log only what the
  firmware sees (ADR 0021).
- **Delaying `led_on` too:** it would hide short flashes, which are real
  uses of the LED, and its time would be late for no benefit.
