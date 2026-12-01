# 0021. Hardware event log: real events only, its own file and switch

- **Status:** Accepted
- **Date:** 2026-12-01

## Context

The battery log (ADR 0013, 0020) writes one row a minute with the state at
that moment: radio, USB host, charging guess, activity, heap. Anything that
happens between two rows is invisible: a 20-second update check that turns
Wi-Fi on and off, the screen going off and on, an app that runs for 30
seconds. To understand battery drain and RAM use, the owner wants a record of
when hardware things happen, to line up with the battery log.

The owner's rule: log only events the firmware actually sees, never states
and never guesses.

## Decision

- **A separate file per boot**,
  `/files_sakura/logs/events/log_events_<boot>[-<UTC date>].csv` (ADR 0014),
  columns `boot,uptime_ms,utc,event,detail,fw_version,activity,app_version`.
  `boot` and `uptime_ms` use the same clock as the battery log, so the two
  files line up. `fw_version` is on every row; `app_version` is filled while
  an app runs.
- **Its own switch**, Settings > "Event log", off by default, saved in flash
  (`events` preferences). Turning it on or off is logged (`log_on`,
  `log_off`); a boot with it on logs `boot` with the reset reason.
- **Events logged:**
  - `screen_off`; `screen_on` (detail: the backlight level it came back at);
    `brightness` (detail: the new level, only when it changes while the screen
    is on). From `screen_off.cpp`.
  - Wi-Fi, from the driver's own events through `WiFi.onEvent()`: `wifi_on`,
    `wifi_off`, `wifi_connected` (SSID), `wifi_disconnected` (reason code),
    `wifi_got_ip`, `wifi_lost_ip`, `wifi_scan_done` (count). No change to the
    protected `wifi_setup.cpp`.
  - `usb_host_on` / `usb_host_off`: a USB host started or stopped sending
    frames (`usb_serial_jtag_is_connected()`, checked every second). Being
    plugged in at boot is not an event and is not logged.
  - `clock_set`: the clock was set from the internet (each sync).
  - `activity`: the launcher started an app, an update, Wi-Fi setup, and so on
    (detail: the new activity), and back to `launcher`.
- **Not logged, on purpose:** charging start/stop and "battery switched off".
  The Cardputer ADV has no charger status pin and USB 5 V reaches no GPIO
  (battery_detect.h), so both are guesses from the voltage. A wall charger or
  a power-only cable is invisible to the USB host check. Bluetooth: no
  firmware code turns it on yet. Sleep and the LED are not features yet; they
  should call `events::log()` when they are built.
- **Writing:** `events::log()` only puts the event in a 12-entry queue under
  a mutex (any task, not interrupts). The battery task, which already writes
  the SD card every minute, empties the queue every 10 ms. If the queue fills
  (the card stalls), the next row is `events_dropped` with the count.

## Consequences

- About 1.4 KB more static RAM (the queue) and 1 KB more stack for the
  battery task, which now writes both logs. Nothing extra while the switch is
  off except that RAM.
- Boot-time Wi-Fi start is missed: `main.cpp` (protected) starts Wi-Fi before
  `app_setup()`, where the listener is registered. The connect and got-IP
  events that follow a few seconds later are caught. Moving
  `events::begin()` earlier needs a one-line change in `main.cpp`.
- A handoff to the launcher restarts at once, so events queued in the last
  10 ms before it are lost.
- Two tasks write the SD card (the main loop for apps, the battery task for
  logs), as the battery log already did.

## Alternatives considered

- **Events as rows in the battery log:** mixes two row kinds with different
  columns in one CSV and gives events minute-rounded context. Rejected.
- **Logging state changes the firmware guesses (charging):** against the
  owner's rule; the battery log already records the guess every minute.
- **Hooking `wifi_setup.cpp` directly:** protected, and the driver's events
  are the ground truth anyway.
- **Its own writer task:** another 4 to 6 KB of stack on a device with no
  PSRAM. The battery task already wakes every 10 ms.
