# 0032. Low-level backlight and panel control for apps

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

The RGB LED gets its power through GPIO38, the backlight's PWM pin, so it only
works with the backlight at full (#27, ADR 0023, 0024). A different PWM might
change that, and standby dim (#36) needs to know how dim the screen can go.
Issue #37 asks for an app that can try every backlight and panel setting and
record what each does to the screen, the LED and the battery.

None of this was in the app API. M5GFX owns the backlight (`Light_PWM`: LEDC,
256 Hz, 9 bits, offset 16, attached with Arduino's `ledcAttach`) and the panel
(ST7789 over 3-wire SPI at 40 MHz, readable at 16 MHz). The screen has six
pins: G38 backlight, G36 clock, G35 data (both ways), G34 command/data, G37
chip select, G33 reset. Only G38 and G36 have anything to tune; the others are
one data link and are not useful on their own.

A bad setting can leave the screen dark or unreadable, so the owner asked for
every setting on its own key with sound, and a reset key.

## Decision

- **New app functions** (`docs/APP_API.md`): `backlight.pwm/fade/gpio/info/
  default`, `lcd.sleep/display/idle/invert/color_depth/gamma/partial/
  frame_rate/porch/spi_clock/status/refresh_hz/reset`, and `sys.temp()`.
  They live in `firmware/src/app/backlight_lab.*` and `panel_lab.*`
  (unprotected), called from `api.cpp`.
- **Backlight ownership.** The first `backlight.*` call detaches M5GFX's LEDC
  channel and attaches its own. `restore()` hands the pin back
  (`ledcDetach`, then M5GFX's `light()->init()` at the current level, 0 while
  the screen is off). It runs on app exit (`api::cleanup()`), on
  `backlight.default()`, and first thing in `screen_off::setBrightness()`, so
  the LED code, `screen.brightness()` and the home screen never see a
  backlight they didn't set. Screen-off mode (G0) darkens the app's PWM or
  steady level and brings it back on wake-up.
- **Panel reset is the undo.** Every panel setting marks the panel changed;
  on exit (or `lcd.reset()`) the firmware pulls G33 low and runs M5GFX's own
  panel init again, then puts back its inversion, 16-bit color, rotation,
  40 MHz clock and brightness. This one path undoes everything, including
  settings M5GFX never sets (frame rate, porch, gamma, partial), because the
  hardware reset returns them to their power-on values.
- **Where the limits are.** The firmware refuses only what the hardware
  can't do (bits outside 1..14, freq x 2^bits over 80 MHz, a frequency the
  LEDC dividers can't make, values outside each register's range) and keeps
  the panel's timing rule (120 ms between sleep in and out, 5 ms after
  either). Out-of-spec but possible settings (SPI at 80 MHz, above the
  panel's ~62 MHz) are allowed by the API; the app gates them behind a
  "limit break" key, as `apps/led` does for LED brightness above 64. The
  panel's analog voltages (VCOM, VRH, power control) are not exposed: no
  question in #37 needs them, and a wrong value can make the screen
  unreadable and, if left long, cause ghosting.
- **Logging** (ADR 0021, 0028). Toggles log one `panel` row each (they are
  key presses). Sliders log once settled (1 s, at least every 10 s while they
  keep changing; `settle_log.h`, host-tested): `backlight_lab` with the whole
  PWM state, `panel_timing` with rate, porch and SPI clock. A hardware fade
  is the LEDC's own work; only its result is logged. The device log's
  `backlight_avg` column uses the app's real duty (scaled to 0..255) while
  the app owns the pin, not M5GFX's stale level.
- **Readback.** `lcd.status()` (RDDST) shows whether each panel setting
  really took effect; `lcd.refresh_hz()` times the panel's scanline (GSCAN)
  for the real refresh rate; `backlight.info()` gives the LEDC's real
  frequency and duty. The app logs these with every row.

## Consequences

- An app can make the screen unreadable while it runs. Recovery is the app's
  reset key, Fn+` (exit restores everything), or a power cycle. The app
  keeps all its keys working with the screen off (`screen.off_keys`).
- `backlight.fade()` installs the LEDC fade interrupt while the app runs;
  Arduino uninstalls it when `restore()` detaches the channel. Every detach
  first stops any fade through the driver, so the interrupt never runs on a
  freed fade service.
- A panel reset takes about 0.2 s and loses the screen's contents; the
  home screen redraws after the app exits.
- The scanline and status reads use the panel's read path, which nothing
  else in the firmware used. If the panel answers wrongly, the app shows
  "no answer" or "differs"; nothing else depends on them.
- `screenlab` is a big app (about 90 KB of the ~120 KB app memory in the
  simulator, most of it the code itself).

## Alternatives considered

- **Stay inside M5GFX** (`M5.Display.setBrightness()` only): can't change
  the frequency, resolution or offset, which is the whole question.
- **Limits in the firmware** (refuse 80 MHz SPI): the point of the app is to
  try the edge; the gate belongs in the app's UI, where the user can see and
  lift it.
- **Restoring each panel setting by command** instead of a hardware reset:
  needs the power-on value of every register M5GFX doesn't set, and misses
  anything forgotten. The reset can't miss anything.
- **Saving the app's settings across runs**: a setting that made the screen
  unreadable would come back at the next start. The app always starts at the
  defaults.
