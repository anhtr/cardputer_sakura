# 0033. CPU clock and light sleep for apps

- **Status:** Accepted
- **Date:** 2026-12-03

## Context

Issue #51 asks for an app that changes the CPU clock, sleep between frames and
frame pacing by hand, and shows what each does to battery drain, temperature
and speed. Three questions: how much drain each clock step saves (idle and
drawing), whether anything breaks at 80 MHz or below (screen, SD card, Wi-Fi,
sound, keyboard), and whether light sleep is worth it for apps that wait for
keys. It follows the Screen Lab pattern (ADR 0032).

What the platform allows (Arduino-ESP32 3.3.13 on ESP-IDF 5.5, as pinned in
`firmware/platformio.ini`):

- `setCpuFrequencyMhz()` takes 240, 160 and 80 MHz from the PLL, and 40, 20,
  10, 8, 5, 4, 2 and 1 MHz from the 40 MHz crystal. With the PLL the bus clock
  (APB) stays at 80 MHz. From the crystal it follows the CPU down
  (`calculateApb()` in the core's `esp32-hal-cpu.c`), so every peripheral
  clocked from APB slows by the same factor. Of the drivers this firmware
  uses, only Arduino's SPI (the SD card) registers to follow the change; M5GFX
  (the screen's SPI) and the LEDC (backlight) do not. `millis()`, the freeze
  check and the boot guard run on `esp_timer` (the S3's SYSTIMER, fed from the
  crystal), so their time is the same at any clock.
- Automatic light sleep needs ESP-IDF power management (`esp_pm_configure`
  with `light_sleep_enable`) and tickless idle. The core's prebuilt libraries
  are compiled with `CONFIG_PM_ENABLE` off (`esp32s3/sdkconfig` in
  `esp32-arduino-libs` 3.3.13), so `esp_pm_configure` returns "not supported".
  Timed light sleep (`esp_sleep_enable_timer_wakeup` + `esp_light_sleep_start`)
  does not need it.
- Wi-Fi needs the 80 MHz bus clock: its driver holds the `ESP_PM_APB_FREQ_MAX`
  lock while it runs (ESP-IDF power management guide). Apps without a
  `-- network:` line run with Wi-Fi off (ADR 0017).
- The updater and app sync run only outside apps (`lua_host::run()` blocks
  `app_loop()` while an app runs).

## Decision

- **New app functions** (`docs/APP_API.md`): `cpu.freq(mhz)`, `cpu.info()`,
  `cpu.light_sleep(ms)`, `cpu.default()`, and `sys.micros()` for timing short
  things. They live in `firmware/src/app/cpu_lab.*` (unprotected), called from
  `api.cpp`.
- **Undo on exit.** `api::cleanup()` calls `cpu_lab::restore()` first, before
  the backlight, panel and LED are put back, so they and everything after the
  app (updater, app sync, Wi-Fi) run at 240 MHz with the normal bus clock.
  Light sleep needs no undo: each call ends with the chip awake.
- **Where the limits are** (as in ADR 0032). The firmware refuses only what
  can't work: a clock the chip doesn't accept, a clock below 80 MHz or light
  sleep while Wi-Fi is on, and a sleep outside 1..1000 ms (one call, like
  `sys.sleep`). The app offers 240, 160 and 80 MHz, and puts 40, 20 and 10 MHz
  behind its limit break key, because the bus clock slows with them. The
  lower crystal clocks (8 down to 1 MHz) are allowed by the API but not
  offered: no question in #51 needs them.
- **Light sleep is timed, called by the app.** The app calls
  `cpu.light_sleep(ms)` in each `on_frame`; the sleep does not count toward
  the 3 s freeze limit (`lua_host::touch()` after it). Automatic light sleep
  is not added: it needs a rebuild of the framework with a custom sdkconfig,
  which changes the build pipeline (protected) and every build's footprint.
- **Frame pacing stays in the app.** `on_frame` keeps its fixed ~30 per
  second (`kFrameMs` in the protected `lua_host.cpp`); the app's pace setting
  decides how often it does its work (drawing). The firmware's own loop still
  polls the keyboard every 2 ms between frames.
- **Logging** (ADR 0021, 0028). One `cpu` event with the clock and the sleep
  (`"80 MHz sleep 20 ms"`), once a run of changes settles (`settle_log.h`).
  Light sleep counts as "off" once the app has not slept for 1 s. The exit's
  restore logs the return to `"240 MHz sleep off"` if it changed anything.

## Consequences

- Below 80 MHz the screen's SPI, the backlight PWM and the speaker run slower
  for as long as the app keeps that clock: drawing takes longer, the backlight
  may flicker (at 10 MHz it runs at 32 Hz), tones drop in pitch. All of it
  returns with 240 MHz on exit. This is what the app is for.
- Everything runs slower at a low clock, but the 3 s freeze limit counts real
  time. An app that draws a lot at 10 MHz can be stopped with "app froze"; the
  exit still restores 240 MHz.
- During light sleep no keys are read, sound stops, the backlight PWM may
  stop high or low (it is clocked from the bus), the battery task pauses, and
  the USB serial log may drop. An SD card write from the battery task can be
  paused mid-transfer; SPI mode allows a stopped clock, so it carries on.
- The SD test writes the same 4 KB to `sdtest.txt` in the app's data folder
  every time, so the name is never reused for different data (ADR 0014).
- Expected answers, to check on the device (the app's log has the numbers):
  1. The ESP32-S3 datasheet lists a lower active-mode current at each lower
     clock with the CPU busy (its "Current Consumption" table). Idle,
     the difference should be smaller: FreeRTOS's idle task already waits
     with the CPU clock gated between the firmware's 2 ms polls. The screen's
     backlight draws far more than the CPU, so the battery may show little.
  2. At 80 MHz nothing should break (the bus clock stays at 80 MHz). Below
     it: the screen and SD card slow down but should work, the backlight PWM
     drops in frequency, sound drops in pitch, and Wi-Fi can't run (refused).
     The keyboard (I2C) is the part to watch: the app counts key presses.
  3. Light sleep stops the CPU and the bus clocks, so it should save more than
     a lower clock, at the cost of missed short key presses and a backlight
     that may flicker.

## Alternatives considered

- **ESP-IDF power management (DFS and automatic light sleep)**: the right
  tool for a real power saving mode, but it needs `CONFIG_PM_ENABLE` and
  tickless idle, which means building the framework from source with a custom
  sdkconfig. Worth doing later if this app shows light sleep pays off.
- **Frame pacing in the firmware** (`sys.frame_ms()` setting `kFrameMs`):
  needs a change to the protected `lua_host.cpp`. The app's own pacing
  answers the question; the firmware setting can follow if apps need it.
- **Leaving the clock low after the app** (a system-wide setting): the
  updater, app sync and Wi-Fi would run at an untested clock. Not until the
  answers are in.
- **No limit below 80 MHz in the firmware**: Wi-Fi at a crystal clock is not
  supported by ESP-IDF and could crash the device, so it is refused there,
  not left to the app.
