# 0034. Wi-Fi radio settings for apps

- **Status:** Accepted
- **Date:** 2026-12-03

## Context

Issue #52 asks for an app that changes the Wi-Fi radio settings by hand and
shows what each does to signal, speed and battery drain: the transmit power,
the power save mode and listen interval, the protocol (802.11 b, g, n) and
bandwidth (HT20, HT40), and the radio being off or on. Three questions: how
much drain each power save mode and transmit power saves (idle and while
downloading), the lowest transmit power that still keeps updates working
where the device is used, and whether the firmware's own defaults should
change. It follows the Screen Lab and CPU Lab pattern (ADR 0032, 0033).

What the platform does (Arduino-ESP32 3.3.13 on ESP-IDF 5.5, as pinned in
`firmware/platformio.ini`):

- The settings live in the Wi-Fi driver: `esp_wifi_set_max_tx_power` (2 to
  21 dBm, in 0.25 dBm steps), `esp_wifi_set_ps`, `esp_wifi_set_protocol` and
  `esp_wifi_set_bandwidth`. The listen interval is part of the station config
  (`esp_wifi_set_config`). They need the driver started (radio on).
- The listen interval, protocol and bandwidth are agreed with the router when
  joining, so they take effect on the next join. `WiFi.reconnect()` leaves and
  joins the same network (`esp_wifi_disconnect` + `esp_wifi_connect`) without
  writing a new config.
- `WiFi.mode(WIFI_OFF)` (`wifi_setup::off()`) stops and deinitializes the
  driver, so every setting above is gone. On the next start, Arduino sets the
  power save mode from its own `WiFi.getSleep()` (min modem sleep), and each
  `WiFi.begin()` writes a fresh station config (`STA.cpp`: `memset` to zero,
  so the listen interval is the default 3). The settings never reach flash:
  `WiFi.begin()` overwrites the stored config on every join.
- `wifi_setup` owns turning the radio on and off (ADR 0017): nothing else
  calls `WiFi.mode()` or `WiFi.begin()`. Its `tick()` runs in the app loop
  too, so a background join started from an app completes.
- The updater and app sync run only outside apps.

## Decision

- **New app functions** (`docs/APP_API.md`): `wifi.radio`, `wifi.tx_power`,
  `wifi.power_save`, `wifi.listen_interval`, `wifi.protocol`,
  `wifi.bandwidth`, `wifi.reconnect`, `wifi.info`, `wifi.scan` /
  `wifi.scan_result`, `wifi.ping`, `wifi.tcp`, `wifi.download` and
  `wifi.default`. They live in `firmware/src/app/wifi_lab.*` (unprotected),
  called from `api.cpp`. No file in `firmware/src/system/` changes:
  `wifi_lab` turns the radio on and off only through `wifi_setup`'s public
  `start()` and `off()`, and changes settings only on a radio that is on.
- **Undo on exit: restart the radio.** `api::cleanup()` calls
  `wifi_lab::restore()` right after the CPU clock (ADR 0033). If the app
  changed any setting since the radio last started, it turns the radio off,
  which drops every setting with the driver; `net_policy::afterApp()` then
  starts it again as the home screen wants ("always on": a background join;
  "only when needed": it stays off until something needs it). Putting each
  value back one by one was not chosen: it needs a rejoin for three of them
  anyway, and a restart also clears anything a read-back would miss. An app
  that only reads (or turned the radio off and on itself) causes no restart.
- **Network apps only.** Every `wifi.*` call that turns the radio on needs a
  `-- network:` line (the memory reserve, ADR 0017), and `wifi.download` of an
  `https://` URL needs `-- network: https`, like `net.get`. Turning the radio
  on is refused while the CPU is below 80 MHz (ADR 0033).
- **Where the limits are** (as in ADR 0032, 0033). The firmware refuses only
  what the driver can't do: a transmit power outside 2..21 dBm, a listen
  interval outside 1..100, an unknown mode, a setting while the radio is off.
  The app offers 2 to 20 dBm and listen intervals 1 to 10, and puts 21 dBm
  (above the 20 dBm EIRP limit for 2.4 GHz in the EU) and 20, 50 and 100
  beacons (the router may drop a station that sleeps that long) behind its
  limit break key.
- **Readings without leaving the network.** A scan is started in the
  background and only while connected (`wifi.scan` refuses otherwise), so it
  never gets in the way of `wifi_setup` joining. The ping is one ICMP echo
  over an lwIP raw socket (to the router by default), which times the radio
  link; `wifi.tcp` times the DNS lookup and a TCP connection (to github.com in
  the app), which times the path to the release host. `wifi.download` reads up
  to 1 MB and throws it away, reporting the time until the headers (DNS, TLS,
  the redirect to the asset host) and the time for the body separately. It
  does not count toward the 3 s limit. HTTPClient has no overall deadline,
  so each step has its own: one redirect at most, and per hop 2 s to
  connect, 3 s for TLS (the default is 120 s) and 2.5 s for a reply, about
  15 s in the worst case; the body stops 10 s after the start. The app
  downloads 256 KB of the latest `firmware.bin` from this repo's releases.
  The app pings the router 20 times, one ping per frame so the screen keeps
  moving, and reports the loss, the average, minimum and maximum, the jitter,
  and the first ping apart from the rest: with power save the radio may be
  asleep when it is sent, so it shows the wake-up delay.
- **Link counters.** `wifi_lab` listens to Wi-Fi events (`WiFi.onEvent`, as
  the event log does) and counts, from each app's start, the disconnects
  (not counting the device leaving on purpose), the joins, the last
  disconnect reason and the last time to get an address again. `wifi.info()`
  returns them, so the app can show when a setting makes the link unstable
  before downloads fail.
- **Logging** (ADR 0021, 0028). One `wifi_radio` event with the settings
  (`"tx 8.50 ps max li 10 bgn 20"`) once a run of changes settles
  (`settle_log.h`), and `wifi_radio` `"reset"` when the exit restarts the
  radio. The radio going off and on, joins and scans are already logged
  (`wifi_on`, `wifi_connected`, `wifi_scan_done`...).

## Consequences

- Leaving the app after changing a setting costs a rejoin (1 to 3 s at home)
  with "Wi-Fi: always on". "Check for updates" right after waits for it
  (`wifi_setup::connect()` waits up to 15 s), so it still works.
- If the firmware rejoins during the app (the link dropped at a low transmit
  power, or `wifi_setup` moved to a stronger saved network), `WiFi.begin()`
  writes a fresh config and the listen interval goes back to 3. The other
  settings stay. The app shows the value the radio really has.
- A low transmit power can lose the network while the app runs. The app keeps
  working and shows "joining..."; the exit restarts the radio at the
  firmware's power. This is what the app is for (question 2).
- `wifi.download` and `wifi.tcp` block the app's loop: no keys are read and
  the screen does not change until they return (a download about 15 s
  at worst, a connection about 5 s).
- Answers to check on the device (the app's log has the numbers):
  1. Espressif's figures for the ESP32-S3 (datasheet, "Current Consumption
     in Active Mode": about 280 to 340 mA transmitting at 18 to 21 dBm,
     about 90 mA receiving) and
     the ESP-IDF Wi-Fi guide (modem sleep turns the RF off between beacons)
     suggest: power save matters most while idle (none keeps the receiver on
     all the time), and the transmit power matters most while downloading
     (a download is mostly receiving; the device transmits acknowledgements).
  2. The lowest working transmit power depends on the room. The app lowers it
     step by step; run "speed" at each step and note where it fails.
  3. A change to the firmware's defaults is a separate decision with its own
     ADR, once the numbers are in.

## Alternatives considered

- **Put each setting back on exit** (read them at the first change, set them
  again on exit, then rejoin): no reconnect when only the transmit power or
  power save changed, but more code on the path the updater depends on, and
  it trusts the read-back to be complete. The restart is one call that
  already runs every time an app without network starts.
- **New functions in `wifi_setup`** (protected) for the settings: one owner
  for everything Wi-Fi, but it grows the protected area with code that only a
  test app uses, and every change to the lab would need the owner's review.
  `wifi_setup` keeps owning on and off; the settings of a running radio are
  not part of that decision.
- **A blocking scan** (`WiFi.scanNetworks()`): 2 to 3 s on all channels,
  close to the 3 s freeze limit, and with the screen stopped.
- **`esp_ping`** for the ping: the same raw socket underneath, with a task
  and callbacks; one blocking echo is enough here.
