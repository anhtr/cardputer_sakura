# Architecture decision records

Each file records one decision: what was decided, why, and what it costs.
Records are never rewritten to match later thinking. When a decision changes,
add a new record and mark the old one "Superseded by ADR-NNNN".

| ADR | Decision | Status |
|---|---|---|
| [0001](0001-record-architecture-decisions.md) | Record architecture decisions | Accepted |
| [0002](0002-lua-apps-from-the-sd-card.md) | Features are Lua apps loaded from the SD card | Accepted |
| [0003](0003-arduino-esp32-framework.md) | Arduino-ESP32 (pioarduino) with pinned M5Stack libraries | Accepted |
| [0004](0004-every-push-to-main-ships.md) | Every push to `main` that passes CI ships through GitHub Releases | Accepted |
| [0005](0005-version-scheme.md) | Versions are `MAJOR.MINOR.yymmddNNN`, one per part | Accepted |
| [0006](0006-protected-areas-and-agent-rules.md) | Protected areas, PRs for risky changes, rules as an evolving standard | Accepted |
| [0007](0007-m5launcher-as-the-launcher.md) | M5Launcher is the launcher; Sakura runs as its guest | Accepted |
| [0008](0008-upstream-submodule-plus-patches.md) | Keep M5Launcher as a pinned, unedited submodule plus patches | Accepted |
| [0009](0009-staged-updates-and-rollback.md) | Firmware updates are staged on the SD card; the launcher installs and rolls back | Accepted |
| [0010](0010-one-device-always-behind-the-launcher.md) | One device, always behind the launcher; no standalone mode | Accepted (amended by 0052) |
| [0011](0011-launcher-partition-table-and-growing-slots.md) | Own partition table (1.75 MB launcher slot); Sakura's slot grows | Accepted |
| [0012](0012-launcher-self-update-on-request.md) | The launcher updates itself on request, without Sakura | Accepted |
| [0013](0013-battery-phase-and-drain.md) | Battery icon: phase and drain rate from a measured curve | Accepted (amended by 0029) |
| [0014](0014-sakura-files-on-the-sd-card.md) | Files Sakura makes go under /files_sakura, never with a reused name | Accepted (amended by 0018: `configs/`) |
| [0015](0015-screen-off-mode-and-g0.md) | Screen-off mode as its own module; G0 and a hook in both main loops invoke it | Accepted |
| [0016](0016-app-categories-and-settings-submenu.md) | Apps declare a category from a fixed list; system items move to a Settings submenu | Accepted (amended by 0029) |
| [0017](0017-wifi-in-the-background-and-per-app-network.md) | Wi-Fi connects in the background; apps declare `-- network:` and get memory to match | Accepted (amended by 0052) |
| [0018](0018-wifi-networks-on-the-sd-card.md) | Saved Wi-Fi networks in `/files_sakura/configs/wifi.json` (plain text, many networks); no Wi-Fi needed at boot | Accepted (amended by 0019) |
| [0019](0019-device-passphrase.md) | A device passphrase encrypts secrets on the SD card; key kept in flash, salt and check on the card | Accepted |
| [0020](0020-memory-report-and-heap-log.md) | Memory report on request (steps, memtest at each network level); heap columns in the battery log | Accepted |
| [0021](0021-hardware-event-log.md) | Hardware event log: real events only (screen, Wi-Fi, USB host, clock, app start/exit), its own file and switch | Accepted (amended by 0027, 0028) |
| [0022](0022-device-log-and-app-low-point.md) | Battery log renamed to the device log (own module, `logs/device/`); heap low point per app as an `app_exit` event | Accepted (amended by 0027, 0028) |
| [0023](0023-rgb-led-app-api.md) | RGB LED for apps (`led.set`, `led.brightness`): borrowed while the app runs, off on exit; backlight held at full while in use (shared power pin) | Accepted, partly superseded by 0024 (amended by 0043) |
| [0024](0024-app-may-dim-backlight-with-led.md) | Apps may dim the backlight with `screen.brightness()` while using the LED (it then flickers) | Accepted (amended by 0043) |
| [0025](0025-sync-files-to-a-github-repo.md) | Sync `/files_sakura` to a GitHub repo set on the device (per-device folder, encrypted secrets only, growing files re-uploaded whole) | Accepted (amended by 0029) |
| [0026](0026-low-battery-power-off.md) | Warn at 3.35 V, turn off (deep sleep) at 3.30 V to protect the battery | Accepted |
| [0027](0027-backlight-column-and-led-events.md) | `backlight_avg` column in the device log; `led_on`/`led_off` in the event log | Accepted |
| [0028](0028-brightness-events-logged-once-settled.md) | `brightness` events logged once the level settles for 1 s (at least every 10 s while it keeps changing) | Accepted |
| [0029](0029-home-screen-tile-grid.md) | Home screen as a 3-column tile grid (Favorites, All apps, Settings, categories); type to search, Alt + letter opens a tile; black/yellow, inverted selection | Accepted |
| [0030](0030-led-off-logged-once-settled.md) | `led_off` logged once the LED has stayed dark for 1 s, so blinking is one `led_on` row | Accepted |
| [0031](0031-local-dev-in-wsl.md) | Build and check in WSL (as CI); Windows only for USB; local firmware installed from the SD card, never `pio run -t upload` (it erases the launcher) | Accepted |
| [0032](0032-low-level-backlight-and-panel-for-apps.md) | Apps may drive the backlight PWM and the ST7789 panel directly (`backlight.*`, `lcd.*`); undone on exit by handing the pin back to M5GFX and a hardware reset of the panel; out-of-spec values gated in the app, not the firmware | Accepted |
| [0033](0033-cpu-clock-and-light-sleep-for-apps.md) | Apps may set the CPU clock (`cpu.freq`) and light-sleep between frames (`cpu.light_sleep`); 240 MHz is put back first thing on exit; below 80 MHz refused while Wi-Fi is on, and gated in the app; automatic light sleep not available (framework built without power management) | Accepted |
| [0034](0034-wifi-radio-settings-for-apps.md) | Apps may set the Wi-Fi transmit power, power save, listen interval, protocol and bandwidth (`wifi.*`), scan, ping and time a download; undone on exit by restarting the radio; turning it on and off stays with `wifi_setup`; out-of-range values gated in the app | Accepted |
| [0035](0035-motion-sensor-for-apps.md) | Apps may set the BMI270 motion sensor (rate, range, filter, power modes, step counter, any/no-motion) and read it (`imu.*`) through its registers; undone on exit by running M5Unified's setup again; features polled, interrupt pins unused; off-datasheet combinations gated in the app | Accepted |
| [0036](0036-lora-radio-for-apps.md) | Apps may use the SX1262 LoRa radio on M5Stack's cap (`lora.*`, through RadioLib): receive, scan the band, tune, and send single packets only when armed and only inside 902-928 MHz; asleep and off the SD card's bus on exit | Accepted |
| [0037](0037-apps-leave-memory-free.md) | Lua may not take the last 16 KB of free heap: its allocator checks the real free heap as well as the app's limit, so garbage is collected instead of firmware code running out and resetting the device | Accepted |
| [0038](0038-license-free-lora-sending.md) | The firmware sends LoRa only as the US allows without a license: two bandwidths inside 902-928 MHz, and at most -7 dBm below 500 kHz; LoRa Lab's limit break gives the widest legal ranges (changes ADR 0036) | Accepted |
| [0039](0039-gps-receiver-for-apps.md) | Apps may use the GPS receiver on M5Stack's LoRa cap (`gps.*`): position, satellites, raw messages and its settings; the firmware switches on only GPS, Galileo and WAAS, the ones the US allows without a license, at every startup and in every app, and holds back a position made with others; positions stay out of the logs unless asked for | Accepted |
| [0040](0040-gps-orbit-data-over-wifi.md) | An option, off by default: the home screen downloads the GPS satellites' orbits (NOAA, hourly) before a GPS app opens, and the firmware gives them to the receiver with the time and a rough place, for weaker signals and a faster fix; the place stays in the device's flash, and switching it off erases it; nothing is saved for good in the receiver | Accepted (amended by 0041) |
| [0041](0041-gps-orbit-data-clock-and-retries.md) | GPS orbit data uses the time kept over a restart, waits up to 20 s for it after a power-off, takes its memory before Wi-Fi comes on, and holds off for 10 minutes only when there is no Wi-Fi | Accepted |
| [0042](0042-microphone-for-apps.md) | Apps can use the built-in microphone: the audio codec's own settings, levels, wave, spectrum and registers; off unless an app asks; only `mic.record()` saves sound, up to 10 s a clip, in `/mic_clips` on the SD card, which is never synced; the speaker and the microphone take turns; the 3.5 mm port is output only | Accepted |
| [0043](0043-led-timing-and-flash-limit.md) | LED Lab: apps may set the RGB LED's bit timing (`led.timing`), through a bus of ours under M5Unified's LED code; undone on exit; no pattern flashes more than 3 times in any second, and with a dim backlight the color is sent at most twice a second; current and light calculated from the datasheet | Accepted |
| [0044](0044-screen-lab-controls-and-flash-limit.md) | Screen Lab gets the other Labs' controls and help; its backlight PWM stays at 100 Hz or more, changes of the whole screen or the LED wait 170 ms for each other, and with a dim backlight the LED is sent at most twice a second, so nothing in it flashes more than 3 times a second | Accepted |
| [0045](0045-screen-lab-tests.md) | Screen Lab: a guided test of when the LED keeps its color under a dimmed backlight (the user answers, the app keeps the table), and LED Lab's battery test for the backlight and the panel; tests borrow the settings and put them back; three more log columns at the end | Accepted |
| [0046](0046-wifi-lab-without-a-screen-buffer.md) | Wi-Fi Lab draws without a screen buffer, which often finds no memory with Wi-Fi on, and sends only what changed, so the screen does not flash; its transmit power goes along the steps the radio really has, up to 20 dBm; its limit break is only for the listen interval now; the other Labs' controls and help; tests for the lowest power that works and for what a setting costs the battery, which borrow the settings and put them back | Accepted |
| [0047](0047-wifi-lab-downloads-without-https.md) | Wi-Fi Lab downloads its test file over plain HTTP from Ubuntu's archive: HTTPS takes about 63 KB while it runs, more than the app leaves free (amends 0034 and 0046) | Accepted |
| [0048](0048-screen-lab-led-test-keeps-the-pin.md) | Screen Lab's LED test changes only the duty after the LED is red, answers with Y and N, and skips a frequency the chip refuses (the limit is 40 MHz, not 80); amends 0045 | Accepted |
| [0049](0049-wifi-lab-power-run-in-the-dark.md) | Wi-Fi Lab: one start runs all battery tests 3, 5 or 10 times in rounds, with the screen, the motion sensor and the LoRa radio off and the processor at 80 MHz; every try is logged, the page shows averages with a 95% margin (amends 0046) | Accepted |
| [0050](0050-wifi-lab-power-goes-on-after-a-lost-link.md) | Wi-Fi Lab: the POWER run repeats only the reading that a lost link cut off, leaves out a try after 6 breaks in a row, restarts the radio, and ends after 5 minutes without a link, with the reason on the page and in the log (amends 0049) | Accepted |
| [0051](0051-meshcore-chat.md) | MeshCore app: the Public channel, people and private messages on the MeshCore mesh, without repeating for others; the protocol is Lua, written anew and checked against MeshCore's code; new for apps: hashes, AES and signatures (`crypto.*`) with a key pair kept in flash, and files that are never synced (`private.*`) | Accepted |
| [0052](0052-esp-now-for-apps.md) | ESP-NOW for apps (`espnow.*`): the radio on without a network (`wifi_setup::startAlone()`), channels 1 to 11, not encrypted; ESP-NOW Lab, and its other end for a Cheap Yellow Display in `companions/`, built by CI and installed over USB | Accepted (amends 0010, 0017) |

## Writing a new one

Copy [template.md](template.md) to `NNNN-short-title.md` with the next
number, fill it in, and add a row above. Write it in the same pull request as
the change it describes.
