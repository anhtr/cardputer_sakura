# 0035. Motion sensor settings and readings for apps

- **Status:** Accepted
- **Date:** 2026-12-04

## Context

Issue #54 asks for an app that changes the motion sensor's settings by hand
and shows its live readings, noise, tilt and battery drain, to answer three
questions: what noise and drain each data rate and mode gives, which settings
make tilt or shake usable as input, and whether a step counter or
wake-on-motion is possible. It follows the Screen Lab pattern (ADR 0032).

What the hardware and libraries say (M5Unified 0.2.29, as pinned):

- The sensor is a **Bosch BMI270** (accelerometer and gyroscope; chip id
  0x24). M5Stack's Cardputer ADV page lists it on G8 (SDA) and G9 (SCL), and
  M5Unified's pin table for `board_M5CardputerADV` puts the internal I2C bus
  there too. The keyboard controller (TCA8418, 0x34) and the audio codec
  share that bus.
- `M5Cardputer.begin()` runs `M5.Imu.begin()`, which finds the BMI270 at
  0x68 or 0x69, soft-resets it, uploads Bosch's 8 KB feature config, and
  turns on the accelerometer, the gyroscope and the temperature sensor with
  power save off (`auxSetupMode()` writes `PWR_CTRL = 0x0E`). The rest stays
  at the chip's reset values: accelerometer 100 Hz, ±8 g, performance mode;
  gyroscope 200 Hz, ±2000 °/s. Nothing in the firmware reads it after that:
  `M5.update()` does not touch the IMU.
- The keyboard is read through the same `m5::I2C_Class` driver
  (`M5.In_I2C`), from the same task, only when its interrupt line (G11) says
  a key changed. So the sensor and the keyboard never collide on the bus; a
  long run of sensor reads only delays the next keyboard poll.
- Where the BMI270's INT1 and INT2 pins go is not in M5Stack's docs, in
  M5Unified or in M5Cardputer. The 14-pin header's "INT" is G4, a user pin.
- The feature config M5Unified uploads is Bosch's standard BMI270 one: step
  counter, any-motion, no-motion, significant motion, wrist gestures. It has
  no tap detection.

## Decision

- **New app functions** (`docs/APP_API.md`): `imu.read()`, `imu.temp()`,
  `imu.accel()`, `imu.gyro()`, `imu.power()`, `imu.feature()`,
  `imu.events()`, `imu.info()`, `imu.reset()`. They live in
  `firmware/src/app/imu_lab.*` (unprotected), called from `api.cpp`; the
  settings-to-register logic is in `imu_logic.h`, host-tested.
- **Registers, not M5.Imu.** The settings the issue asks for (rate, range,
  filter, power modes, features) are not in M5Unified's API, so `imu_lab`
  reads and writes the BMI270's registers through `M5.In_I2C` at 400 kHz,
  as M5Unified's own driver does. Readings are scaled with the range read
  back from the chip in the same call, so they are never stale.
- **Undo on exit.** `api::cleanup()` calls `imu_lab::restore()`, which runs
  `M5.Imu.begin()` again if the app wrote anything. That is the same soft
  reset and config upload as at boot, so "default" means exactly the boot
  state, features included. It takes about 0.3 s, only after an app that
  changed something. `imu.reset()` does the same from the app.
- **Where the limits are** (as in ADR 0032). The firmware refuses only what
  can't be encoded (a rate or range the chip has no code for, a filter value
  outside its bits). Nothing a setting can do harms the chip; an invalid
  combination just gives no new data, which is worth seeing. The app keeps
  the combinations the datasheet's table doesn't list (performance mode
  below 12.5 Hz, low power above 400 Hz, the reserved filter codes) behind
  its limit break key.
- **Features by polling.** `imu.events()` reads the feature status register
  (cleared on read) and the step count. The features are mapped to INT1 in
  the chip (as Bosch's examples do), but INT1's output stays off: with the
  pin's wiring unknown, the firmware never drives it.
- **Logging** (ADR 0021, 0028). One `imu` event with the main settings
  (`"a100Hz/8g g200Hz/2000"`, plus `ps`, `steps`, `move` when on), once a run
  of changes settles (`settle_log.h`). The text is worked out once per change,
  so the loop does no I2C for the log. The exit's restore logs the return to
  the boot settings if it changed anything.

## Consequences

- An app that reads the sensor many times a frame makes that frame longer
  (each read is two I2C transfers, about 0.3 ms at 400 kHz) and so delays
  the next keyboard poll by that much. The app's POLL setting (up to 32 reads
  a frame) and its key counter measure it.
- Apps can now use tilt and shake as input with `imu.read()` alone, at the
  boot settings, with no setup.
- The sensor draws power from boot onwards with both sensors on in
  performance mode, as it did before this change. Putting it to sleep at
  boot is left for later (below).
- Expected answers, to check on the device (the app's log has the numbers):
  1. Noise: the datasheet gives the accelerometer about 160 µg/√Hz and the
     gyroscope about 0.008 °/s/√Hz in performance mode, so the standard
     deviation should grow with the rate (the bandwidth follows it), drop
     with osr4/osr2 and with more averaging in low power, and drop with the
     gyroscope's noise_perf. Drain: the datasheet puts both sensors in
     performance mode under 1 mA, and the low-power modes far lower. The
     device as a whole draws tens of mA with the screen on, so the battery
     reading will most likely show no difference; the noise answer is the
     useful one.
  2. Tilt for games: the accelerometer at ±2 g, 50 to 100 Hz, performance
     mode with the normal filter, read once a frame, with a small dead zone
     (the bubble level shows how still it reads). Shake: ±8 g or more, and the
     any-motion feature or a threshold on the change between frames.
  3. The step counter and any-motion work by polling while an app runs.
     Wake-on-motion from deep sleep needs a BMI270 interrupt pin wired to an
     RTC GPIO of the ESP32-S3; that needs the schematic, and is a separate
     feature.

## Alternatives considered

- **Sleep the sensor at boot** (both sensors off, or the accelerometer in
  low power): saves well under 1 mA. Not now: the drain answer above should
  first show whether it is measurable, and apps would then need to turn it
  on.
- **Restore by writing the registers back** instead of `M5.Imu.begin()`:
  faster, but it would have to undo feature-page writes too, and could
  drift from what boot does. The full setup is slower but is the boot state
  by construction.
- **Use the interrupt pins** (for features, or to time data-ready): the
  wiring isn't documented, and driving an unknown line could fight whatever
  it is connected to. Polling answers every question in #54.
- **Limits in the firmware**: there is nothing to protect; the app's limit
  break keeps the datasheet's table visible.
