# 0026. Warn at 3.35 V, turn off (deep sleep) at 3.30 V

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

The first logs synced with File sync (ADR 0025) show boot 10 running the
battery down to 2.9 V, until the chip browned out. Lithium cells wear out
when run below about 3.0 V. The firmware had no low-battery protection; the
icon only turned red (Low phase, ADR 0013) about 2 hours before the end.

The Cardputer ADV has a hardware power switch and no way for the firmware to
cut its own power. Deep sleep with no wake-up source is the closest thing:
the chip stops, and only the switch (or reset) starts it again. Any power-on
goes through the launcher (ADR 0009), so this needs no change to the boot
path.

## Decision

- **Thresholds** (in `firmware/src/app/low_battery_logic.h`, tested on the
  host): a warning at 3.35 V and power-off at 3.30 V, each only after the
  smoothed voltage has stayed at or below the line for a whole minute, so a
  short sag never acts. A line is cleared once the voltage is 30 mV above it.
  From boot 10: the warning comes about 40 minutes before power-off, and
  power-off about 70 minutes before the brownout, giving up about an hour of
  a ~22 hour charge.
- **Nothing happens while charging or with the battery switched off** (on
  USB): the voltage then says nothing about the charge.
- **Warning:** a full screen, "Battery low", over whatever runs (home screen,
  app or system screen), shown once each time the level gets there, closed by
  any key or after 8 s. It wakes the screen if it was off, without the 1 s
  wait after waking (no key woke it, so the first key closes it). The key
  that closes it does not reach the app. Afterwards the home screen redraws,
  and an app that draws to a buffer (`screen.buffered(true)`) gets its frame
  put back. Logged as `battery_low`.
- **Power-off:** a 10 s "Battery empty" screen, then Wi-Fi off, LED off,
  panel asleep, backlight pin held low, and deep sleep with no wake-up
  source. Deep sleep clears RAM, so first the battery task writes the
  device log's row for the minute so far and the queued events (`power_off`
  among them), and says when both are on the card (`battery::writeNow()`, 2 s
  at most); the chip sleeps only then, with no SD card write in progress. Not while a fresh build is still proving itself (its first 20 s): the
  boot guard would read it as a crash.
- **Where:** `low_battery::tick()` from `sys_input::tick()`, the hook every
  loop already calls (home screen, apps, system screens), once a second.
  Everything is in `firmware/src/app/`; no protected file changes.

## Consequences

- The cell stays well above 3.0 V, including the small drain while asleep.
- An app is stopped without `on_exit`; apps must save as they go (issue #6).
  `docs/APP_API.md` says so.
- An app that draws straight to the screen and only on a key keeps showing
  the warning until its next key. Telling every app to redraw would need a
  change in the protected app runner (`lua_host.cpp`).
- Turning the device back on without charging boots the launcher and Sakura,
  which turns off again a minute later. The launcher itself has no
  protection (it is upstream code; a patch would need USB to fix if wrong).
- Nothing in RAM survives (Sakura keeps nothing in RTC memory); the SD
  card and flash keep everything else. The device log's last row is a
  partial minute (its `uptime_s` is not a multiple of 60).
- Risk accepted: if the battery task does not answer within 2 s (a stalled
  card), the device sleeps anyway after 300 ms more, and that write may be
  cut. A brownout, which this replaces, cuts writes at a random point anyway.
- The thresholds come from one discharge. They are constants in an
  unprotected header, to tune from more logs.

## Alternatives considered

- **Shut down at 3.0 V or 3.2 V.** More runtime, but closer to the damage
  line and to a brownout under load (boot 10 fell from 3.2 V to 2.9 V in 30
  minutes).
- **Only a warning.** Leaves the device running down to a brownout when
  nobody is looking, which is how boot 10 happened.
- **Deep sleep with G0 to wake** (issue #4). A wake from deep sleep is a reset
  that may not go through the launcher the way a power-on does; left for
  issue #4 with its own look at the boot path.
- **Put it in the battery task.** That task cannot draw on the screen while
  an app owns it; the loop hook can.
