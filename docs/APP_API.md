# Cardputer app API (Lua 5.4)

Apps are folders in `apps/`. Each needs a `main.lua`; other `.lua` files in the
folder can be loaded with `require("name")`. The **first line** should be a
comment with the app's name, which the launcher shows: `-- Snake`. The
**second line** is the app's version: `-- version: 0.1` (MAJOR.MINOR; 0.1 if
missing).
The **third line** is the app's category: `-- category: games`. It is
required; CI fails without it or with a name not on this list
(`tools/app_categories.txt`):

| Category | For |
|---|---|
| `games` | Games and toys |
| `tools` | Everyday utilities: notes, calculator, timers |
| `media` | Audio, pictures, readers |
| `hardware` | Radios (Wi-Fi, Bluetooth, IR, RF, RFID), GPIO, sensors, battery, diagnostics |
| `dev` | Examples, demos, starter templates |
| `other` | Anything that fits none of the above |

The packer writes it to `category.txt` in the app's folder on the SD card. The
home screen does not group by it yet.

An optional line among the first ones says what the app needs from the network
(ADR 0017). Without it the app needs none:

```
-- network: wifi     (or: https)
```

| Line | Wi-Fi while the app runs | Memory kept back for the system | For |
|---|---|---|---|
| (none) | **off** | 24 KB | Everything that does not use `net.*` |
| `-- network: wifi` | on | 32 KB | `net.connected()`, plain `http://` (devices on the local network) |
| `-- network: https` | on | 70 KB | `https://` (most internet APIs) |

An app with no network line gets more memory, because Wi-Fi is turned off
while it runs. If Wi-Fi was off when an app that needs it starts, the launcher
shows "Connecting to Wi-Fi..." first (up to 12 s; Fn+Esc skips). If that fails
the app starts anyway: `net.connected()` is false and `net.get` returns
`nil, error`. `net.get("https://...")` from an app not declared `https`
returns `nil, "https not declared"` at once. The packer writes the level to
`network.txt`; any other value fails CI. The reserves are estimates until
they are measured (issue #11; Settings > Memory report measures them).

## Versions

Every version reads `MAJOR.MINOR.yymmddNNN`, e.g. `0.2.261129001`. You set
`MAJOR.MINOR` by hand; CI adds the build part (UTC date, then the Nth build
that day) and only moves it when that app's own files changed.

- Added a feature to an app: bump its MINOR (`-- version: 0.1` to `0.2`).
- Bug fix or tweak: change nothing; the build part moves on its own.
- MAJOR: only when the repo owner asks.

The launcher shows `MAJOR.MINOR`; its "About" screen lists full versions.

CI compiles every `.lua` file to bytecode and runs every app in a simulator
(`tools/check_apps.sh`). A syntax error or crash fails the build, so it never
reaches the device.

Numbers are 32-bit (integers up to about 2 billion, floats with ~7 digits).
Screen coordinates must be whole numbers: use `//` or `math.floor`, never `/`
alone (`10/3` is a float and is rejected).

## Lifecycle

Define any of these as globals. All are optional.

```lua
function on_start() end         -- once, after main.lua runs
function on_frame(dt_ms) end    -- about 30 times a second; dt_ms since last call
function on_key(k) end          -- once per key press (see below)
function on_exit() end          -- when the app is closing
```

- **Fn+Esc** (Fn + the `` ` `` key, whose Fn legend is Esc) always closes the app. Apps never see it.
- A **single click on G0** turns the screen off. The app is not told and keeps
  running (`on_frame` still runs, drawing still works, and the latest frame
  shows when the screen comes back on), but it gets **no keys**: `on_key` is
  not called and `keys.down()` returns false. Any key or G0 turns the screen
  back on, once it has been off for 1 second; that press is not passed on
  either, nor is anything pressed in the first second after it comes back on. To keep some keys working with the screen off (a music player's
  volume, say), list them with `screen.off_keys()`.
- One call may not run longer than **3 seconds**, or the app is stopped with
  "app froze". Do long work in small pieces across `on_frame` calls.
- An app gets roughly **120 KB** of memory (it depends on what the system is using). It always leaves 16 KB of the device's memory free. Running out raises "not enough memory". An app with many pages can keep each in a file of its own and load only the one on screen: `P = require("page_x")`, then `package.loaded.page_x = nil` so that it goes when `P` does (`apps/miclab`).
- An error shows the message and line number on screen, then returns to the launcher.
- When the battery runs low, a **warning** may cover the screen for a few
  seconds (the app keeps running; redraw on the next frame if you only draw on
  changes), and at 3.30 V the device **turns itself off** without calling
  `on_exit`. Save as you go (ADR 0026).

## Keys

`on_key(k)` gets a table:

| Field | Meaning |
|---|---|
| `k.char` | The typed character (`"a"`, `"A"`, `"7"`, `";"`, `" "`), or `nil` for special keys |
| `k.enter`, `k.backspace`, `k.tab`, `k.space` | Booleans |
| `k.delete` | Fn + Backspace |
| `k.up`, `k.down`, `k.left`, `k.right` | Fn + `;` `.` `,` `/` |
| `k.shift`, `k.ctrl`, `k.alt`, `k.opt`, `k.fn` | Modifiers held |

Without Fn, the arrow keys arrive as `k.char` = `";"` (up), `"."` (down),
`","` (left), `"/"` (right). Games usually accept both.

`keys.down(name)` -> boolean: is a key held right now? `name` is one character
(`"a"`, `";"`) or one of `up down left right enter space backspace tab shift ctrl fn alt opt`.
`up`/`down`/`left`/`right` are true with or without Fn.

## Screen (240 x 135)

Colors are 16-bit numbers. Constants: `screen.BLACK WHITE RED GREEN BLUE YELLOW
CYAN MAGENTA ORANGE GREY DARKGREY NAVY`, or `screen.rgb(r, g, b)` (0 to 255 each).

| Function | |
|---|---|
| `screen.clear([color])` | Fill everything (default black) |
| `screen.text(x, y, text, [color], [scale])` | Text, top-left at x,y. Scale 1 = 6x8 px per character, 2 (default) = 12x16, up to 6 |
| `screen.text_width(text, [scale])` | Width in pixels |
| `screen.rect(x, y, w, h, [color], [fill])` | Rectangle; `fill` true to fill |
| `screen.circle(x, y, r, [color], [fill])` | Circle |
| `screen.line(x1, y1, x2, y2, [color])` | Line |
| `screen.pixel(x, y, [color])` | One pixel |
| `screen.width()`, `screen.height()` | 240, 135 |
| `screen.buffered(on)` | `true`: draw off-screen, then `screen.show()` puts the frame up at once (no flicker, good for games; uses 32 KB, colors slightly reduced). Returns false if there was no memory, which is common with Wi-Fi on: 32 KB in one piece are often not free then. Without a buffer, clearing and redrawing is a visible flash; `apps/wifilab/paint.lua` shows how to send only what changed (ADR 0046) |
| `screen.show()` | Push the off-screen frame (only when buffered) |
| `screen.direct(on)` | `true`: draw straight to the screen in full color even when buffered; the buffer is kept, and `screen.show()` does nothing until `screen.direct(false)`. For a page that needs the full 16-bit colors or draws only what moves. Use this rather than `screen.buffered(false)` to switch back and forth: memory freed that way may not be had back. `nil` on firmware older than this function |
| `screen.overdrawn()` | `true` once after the system drew over the screen (the low-battery warning) and could not put the app's frame back: the app draws straight to the screen (not buffered, or `screen.direct(true)`). Redraw everything. Buffered apps get their frame back by themselves. `nil` on older firmware |
| `screen.brightness(0..255)` | Backlight; restored when the app exits. While the screen is off (G0), the level is kept for when it comes back on. Below 255 it also dims or cuts the LED's power once the app uses `led.*` (see LED) |
| `screen.off_keys({names})` | Keys that still reach the app while the screen is off (G0), without turning it on. Names as in `keys.down()`, e.g. `{"up", "down", "enter"}`; `"up"` means the `;` key it is printed on. Replaces the earlier list; `nil` or `{}` clears it; cleared when the app exits. `nil` on firmware older than this function |

Text uses the 6x8 font as code page 437: each byte of the string is one glyph,
so all 256 glyphs can be drawn, not only ASCII. Write them as Lua byte escapes:
`"\24"` up, `"\25"` down, `"\26"` right, `"\27"` left, `"\248"` degree sign,
`"\3"` heart, `"\219"` full block, and the box-drawing glyphs at 179 to 218.
UTF-8 text (`"→"`, `"°"`) is not decoded: each of its bytes shows as a
separate glyph, so use the byte escapes instead. Each glyph is one character
wide in `screen.text_width`.

## Sound

| Function | |
|---|---|
| `sound.tone(freq_hz, [ms])` | Beep (default 100 ms) |
| `sound.volume(0..255)` | Speaker volume |
| `sound.stop()` | Silence |

While an app has the microphone on, a beep stops it for about a second, and
there is none while a clip is recorded or played (see Microphone).

## LED

The RGB LED next to the screen (one WS2812). Nothing changes on it until the
app calls `led.*`; when the app exits it is turned off and the brightness goes
back to the default. `led` is `nil` on firmware older than 0.12: check `if led then`.

The LED gets its power through the same pin as the screen backlight. So:

- The first `led.*` call raises the **backlight to full**, and it goes back to
  its earlier level on exit. Below full, the LED loses power many times a
  second and shows the wrong color or flickers. An app can still lower it with
  `screen.brightness()` (the LED app does, to show the effect); then it gets
  that flicker.
- While the **screen is off** (G0), the LED has no power and forgets its color.
  Call `led.set()` every frame (it is cheap), or again once the screen is back.

| Function | |
|---|---|
| `led.set(r, g, b)` | Color, 0 to 255 each; `led.set(0, 0, 0)` is off. Shows at once |
| `led.timing([zero_high, zero_low, one_high, one_low])` | The four times a bit to the LED is made of, in ns: 50 to 5000, rounded to steps of 25. Used from the next `led.set()` on; undone when the app exits. Returns the four in use, or `nil, error` (`"out of range"`, `"LED bus error"`). Without arguments it only returns them (300, 900, 900, 300 unless changed). For testing the LED itself (`apps/led`, ADR 0043): wrong times give wrong colors, up to full white. `nil` on firmware older than 0.25: check `if led.timing then` |
| `led.brightness(0..255)` | Scales the color. Starts at 64 for every app. The curve is squared (output = color x ((level + 1) / 256)^2), so 64 is about 1/16 of full, 128 about 1/4; low levels lose color detail |

`led.brightness()` is not a hardware setting: the LED only takes a 0..255 value
per chip (red, green, blue; there is no white chip), and brightness just scales
those values down before they are sent, losing resolution (at 64, about 17
levels per chip). For exact control, call `led.brightness(255)` once and dim
with the `led.set()` values themselves, as `apps/led` does.

Each call updates the LED right away and is cheap enough for every `on_frame`,
so patterns (blink, breathe, rainbow) are done in Lua. See `apps/led`.

**Never flash more than 3 times a second.** Faster flashes can trigger seizures in people
with photosensitive epilepsy ([W3C, WCAG 2.3.1](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html)).
This includes a color that is sent again and again while the backlight is below full,
since the LED lights up at each `led.set()` and goes dark at the next power gap: send it at
most twice a second then. It includes the screen too: keep `backlight.pwm()` at 100 Hz or more,
and don't let a held or hammered key switch the whole screen back and forth (`apps/screenlab`).

## Backlight and panel, low level

For testing the hardware itself (`apps/screenlab`, ADR 0032). Most apps want
`screen.brightness()` instead. `backlight` and `lcd` are `nil` on firmware
older than 0.16: check `if backlight then`.

Everything here is undone when the app exits: the backlight pin goes back to
the firmware's own PWM, and the panel gets a hardware reset if anything was
changed. A bad setting may leave the screen dark or garbled while the app
runs, so give every setting a key and some sound, and a reset key.

### Backlight (`backlight`)

The backlight is a PWM on GPIO38 from the ESP32's LEDC, and the same pin
switches the RGB LED's power (see LED). The firmware runs it at 256 Hz with 9
bits. The first call below takes the pin over until the app exits, calls
`backlight.default()`, or calls `screen.brightness()` (which hands it back
first). While the screen is off (G0) it is dark, and the app's setting comes
back with the screen.

| Function | |
|---|---|
| `backlight.pwm(freq_hz, bits, duty, [hpoint])` | PWM at `freq_hz` with `bits` of resolution (1 to 14), `duty` out of `2^bits` (`2^bits` = always on), the on-time starting `hpoint` counts into each cycle (default 0). `freq_hz` x `2^bits` must stay within 40 MHz: the timer runs from the 40 MHz crystal and refuses more (seen on the device). Returns the frequency the timer really runs at (it rounds), or `nil, error` if the LEDC refuses; the backlight is then unchanged |
| `backlight.fade(target_duty, ms)` | Hardware fade from the current duty to `target_duty` over `ms` (up to 30000), with no work for the app. Needs PWM mode. `true`, or `nil, error` |
| `backlight.gpio(high)` | PWM off, the pin held steady: `true` = full on, `false` = off |
| `backlight.info()` | `{mode, freq, bits, duty, hpoint, fading}` as the hardware has them now. `mode` is `"default"` (the firmware's PWM), `"pwm"`, `"high"` or `"low"`. `duty` moves during a fade |
| `backlight.default()` | Back to the firmware's PWM at the normal level |

### Panel (`lcd`)

The ST7789 panel's own settings. Each takes effect at once.

| Function | |
|---|---|
| `lcd.sleep(on)` | Panel sleep in (`true`) or out. The firmware keeps the panel's 120 ms gap between the two, so a fast toggle waits |
| `lcd.display(on)` | Display on or off (the panel keeps its memory) |
| `lcd.idle(on)` | Idle mode: 8 colors, less power |
| `lcd.invert(on)` | Inverted colors |
| `lcd.color_depth(bits)` | `16` or `18` bits per pixel; drawing keeps working |
| `lcd.gamma(curve)` | The panel's built-in gamma curve, 1 to 4 (default 1) |
| `lcd.partial(on)` | Partial mode: only the middle half of the screen (a band of columns) is driven |
| `lcd.frame_rate(rtna)` | Refresh rate setting, 0 (119 Hz) to 31 (39 Hz); 15 = 60 Hz, the default. Rates are for the default porch |
| `lcd.porch(back, [front])` | Porch lines, 1 to 127 each (front defaults to back); 12 is the default. Changes the real refresh rate too |
| `lcd.spi_clock(hz)` | SPI write clock, up to 80 MHz (default 40 MHz). It is 80 MHz divided by a whole number, so it rounds down; returns the clock used. The panel's spec ends near 62 MHz |
| `lcd.status()` | The panel's display status (RDDST, 09h) as a 32-bit number, D31 in the top bit (so it is negative when D31 is set; use `>>` and `&`). D17 sleep out, D10 display on, D19 idle, D18 partial, D13 inversion (the board's panel is inverted by default), D22..20 pixel format (5 = 16 bit, 6 = 18 bit), D8..6 gamma curve - 1 |
| `lcd.refresh_hz()` | Measured refresh rate, timed from the panel's scanline over about 0.1 s (the call takes that long), or `nil` if the scanline doesn't move (asleep, display off) |
| `lcd.reset()` | Hardware reset of the panel (its reset pin) and the firmware's setup again: undoes every `lcd` setting and `backlight` too. About 0.2 s. The screen's contents are lost: draw again |

Changes show in the event log (if it is on) as `backlight_lab`, `panel` and
`panel_timing` rows, a slider's run of changes as one row once it settles.

## CPU clock and light sleep

For measuring what the clock and sleeping do to drain, heat and speed
(`apps/cpulab`, ADR 0033). Most apps want neither. `cpu` is `nil` on firmware
older than 0.18: check `if cpu then`.

The firmware runs at 240 MHz. Everything here is undone when the app exits:
the clock goes back to 240 MHz before anything else, so the updater, app sync
and Wi-Fi (which run only outside apps) never see a lower clock.

| Function | |
|---|---|
| `cpu.freq(mhz)` | Sets the CPU clock. 240, 160 and 80 MHz change only the CPU. 40, 20, 10 (and 8, 5, 4, 2, 1) MHz run from the 40 MHz crystal, and the **bus clock follows**: the screen's SPI clock, the backlight PWM frequency, the speaker and other peripherals slow down by the same factor (the SD card adjusts). Returns the clock now, or `nil, error`: `"not supported"`, or `"wi-fi is on"` below 80 MHz (Wi-Fi needs 80; only apps with a `-- network:` line have it on). Everything gets slower, and the 3 s limit per call still counts real time |
| `cpu.info()` | `{mhz, apb_hz, xtal_mhz, supported}`: the clock now, the bus clock (80000000 unless the CPU is below 80 MHz), the crystal, and the clocks the chip accepts as text (`"240, 160, 80, 40, 20, 10, 8, 5, 4, 2, 1 MHz"`) |
| `cpu.light_sleep(ms)` | Light sleep for `ms` (1 to 1000): the CPU stops and peripheral clocks pause, then everything carries on where it was. Returns the microseconds that really passed, or `nil, error` (`"wi-fi is on"`, or the chip refused). Does not count toward the 3 s limit. While asleep no keys are read (a short press may be missed), the backlight PWM may stop high or low, sound stops, and the USB serial log may drop |
| `cpu.default()` | Back to 240 MHz |

Automatic light sleep (ESP-IDF power management, `esp_pm_configure`) is not
available: the Arduino core this firmware is built on is compiled without it.

Changes show in the event log (if it is on) as `cpu` rows (`"80 MHz sleep 20
ms"`), once a run of changes settles.

## Motion sensor (accelerometer and gyroscope)

A Bosch BMI270 on the internal I2C bus (`apps/imulab`, ADR 0035). `imu` is
`nil` on firmware older than 0.20: check `if imu then`. The firmware sets it
up at boot and reads nothing from it, so an app may just call `imu.read()`.

At boot both sensors are on: the accelerometer at 100 Hz, ±8 g, the
gyroscope at 200 Hz, ±2000 °/s, both in performance mode, power save off.
Everything here is undone when the app exits: if the app changed anything,
the sensor is set up again as at boot (about 0.3 s).

The sensor shares its bus with the keyboard controller. Each call is one or
two short I2C transfers (a few hundred µs); the keyboard is read between
frames, so many calls in one frame only make that frame longer.

| Function | |
|---|---|
| `imu.read()` | `ax, ay, az, gx, gy, gz`: the last sample of each sensor, in g and °/s, in the sensor's own axes. A sensor that is off keeps its last sample. Reading faster than the data rate gives the same sample again. `nil, error` (`"no imu"`, `"i2c error"`) if it can't be read |
| `imu.temp()` | The sensor's temperature in °C (steps of 1/512 °C), or `nil` (temperature off, or no reading yet) |
| `imu.accel(odr, range, bwp, perf)` | Accelerometer settings. `odr` in Hz: 0.78, 1.56, 3.12, 6.25, 12.5, 25, 50, 100, 200, 400, 800, 1600. `range` in g: 2, 4, 8, 16. `perf` true is performance mode; then `bwp` is the filter: 0 osr4, 1 osr2, 2 normal, 3 cic (4 to 7 are reserved). With `perf` false (low power, which also needs `power_save`) `bwp` is the averaging: 0 to 7 for 1, 2, 4 ... 128 samples. The datasheet lists performance mode from 12.5 Hz, low power up to 400 Hz; the firmware writes other combinations too, and the chip may then give no data. Returns `true` or `nil, error`; after an error part of the settings may have been written, so read `imu.info()` back |
| `imu.gyro(odr, range, bwp, perf, noise_perf)` | Gyroscope settings. `odr` in Hz: 25, 50, 100, 200, 400, 800, 1600, 3200. `range` in °/s: 125, 250, 500, 1000, 2000. `bwp`: 0 osr4, 1 osr2, 2 normal (3 is reserved). `perf` and `noise_perf` both false is low-power mode (needs `power_save`); `perf` alone is the boot setting; both on is the lowest noise. Returns `true` or `nil, error` |
| `imu.power(acc, gyro [, temp [, power_save]])` | Turns the accelerometer, the gyroscope and the temperature sensor (default on) on or off, and the chip's advanced power save (default off), which the low-power modes need. Returns `true` or `nil, error` |
| `imu.feature(name, on)` | The chip's built-in features, read by polling: `"steps"` (step counter) or `"motion"` (any-motion: a change of 83 mg for 100 ms; and no-motion: under 41 mg for 1 s). They need the accelerometer on. Returns `true` or `nil, error` |
| `imu.events()` | `steps, moved, still`: the step count, and whether any-motion or no-motion fired since the last call. `nil, error` if it can't be read |
| `imu.info()` | `{chip, addr, chip_id, acc, gyro, temp, power_save, acc_odr, acc_range, acc_bwp, acc_perf, gyro_odr, gyro_range, gyro_bwp, gyro_perf, gyro_noise, steps, motion, err, status}`: every setting as read back from the chip (same units as above), the features turned on, and the chip's error (0x02) and status (0x03) registers as numbers. `nil, error` if there is no sensor |
| `imu.reset()` | Sets the sensor up again as at boot, every time (so it also checks the sensor answers). Returns `true` or `nil, error` |

There is no tap detection: the feature set the firmware loads (Bosch's
standard BMI270 config) does not have it. The interrupt pins are not used.

Changes show in the event log (if it is on) as `imu` rows (`"a100Hz/8g
g200Hz/2000"`, plus `ps`, `steps`, `move` when on), once a run of changes
settles.

## LoRa radio

The Semtech SX1262 on M5Stack's Cap LoRa-1262 (or Cap LoRa868), plugged into the
14-pin header (`apps/loralab`, ADR 0036). `lora` is `nil` on firmware older
than 0.21: check `if lora then`.

The radio is off until `lora.start()`. When the app exits it is put to sleep
and nothing more is sent. **Never send without the antenna attached**:
M5Stack warns it can permanently damage the radio.

| Function | |
|---|---|
| `lora.start()` | Resets the radio and sets the defaults below, idle and disarmed. Returns `true` or `nil, error`: `"no lora module"` when nothing answers |
| `lora.stop()` | Puts the radio to sleep |
| `lora.set(name, value)` | Changes one setting (table below); the radio goes on receiving if it was. Returns `true` or `nil, error` (`"out of range"`, `"not started"`, `"sending"`, `"radio: ..."`) |
| `lora.receive()` | Starts receiving, until `lora.standby()`, `lora.sweep()` or `lora.stop()`. Returns `true` or `nil, error` |
| `lora.standby()` | Idle. Returns `true` or `nil, error` |
| `lora.packet()` | The oldest received packet not taken yet: `data, {rssi, snr, signal, freq_error, crc_ok, ms}`, or `nil`. `rssi` and `signal` (the LoRa signal alone, which can be below the noise) in dBm, `snr` in dB, `freq_error` in Hz, `ms` as `sys.millis()`. Damaged packets come too, with `crc_ok` false. Four are kept: call it every frame |
| `lora.rssi()` | Signal strength on the channel now, in dBm. Needs `lora.receive()`; `nil, error` otherwise |
| `lora.sweep(start_mhz, step_mhz, count [, dwell_us])` | Signal strength at `count` (1 to 32) frequencies, `dwell_us` (100 to 10000, default 1000) each, as a list of dBm. The radio first needs up to a few ms at each frequency before it can measure, more at a narrow bandwidth (20 ms at most, when the channel is as quiet as -127.5 dBm), so it blocks for `count` x that plus the dwell. Leaves the radio idle on its own frequency: call `lora.receive()` again |
| `lora.arm(on [, no_switch])` | Allows `lora.send()` until the app exits, `lora.stop()` or `lora.arm(false)`. Returns `true` or `nil, error`: `"no antenna switch"` or `"antenna switch is off"` when the cap's antenna switch can't be checked, because sending into an open switch can damage the radio. Pass `no_switch` true only when the user says it is a Cap LoRa868, which has none. Ask the user whether the antenna is on first |
| `lora.send(data)` | Starts sending one packet of 1 to 255 bytes and returns at once with its time on air in ms (`lora.status()` then counts it in `sent` or `send_errors`), or `nil, error`: `"not armed"`, `"outside 902-928 MHz"`, `"too much power"` (see below), `"over 5 s on the air"`, `"sending"`. The radio receives again afterwards if it was |
| `lora.airtime(bytes)` | Time on air in ms of a packet that long with the settings now |
| `lora.status()` | `{mode, chip_mode, raw, errors, armed, preambles, headers, header_errors, crc_errors, packets, dropped, sent, send_errors}`: `mode` is what was asked for (`"off"`, `"standby"`, `"rx"`, `"tx"`), `chip_mode` what the radio reports, `raw` its status byte, `errors` its device error bits. The counts are since `lora.start()` |
| `lora.info()` | `{chip, version, module, ldro_on}` plus every setting. `module` is `"Cap LoRa-1262"`, or `"no antenna switch"` (a Cap LoRa868, or a Cap LoRa-1262 whose switch didn't answer). `nil, error` when off |
| `lora.registers(addr [, count])` | `count` (1 to 16) of the radio's registers from `addr` (0 to 0xFFF) as a string of bytes. Read only |

| Setting | Values | Default |
|---|---|---|
| `"freq"` | 150 to 960 MHz. The cap's radio parts and antenna are made for 868 to 923 | 915.0 |
| `"bw"` | 7.8, 10.4, 15.6, 20.8, 31.25, 41.7, 62.5, 125, 250, 500 kHz | 125 |
| `"sf"` | Spreading factor, 5 to 12: higher reaches further, slower | 9 |
| `"cr"` | Coding rate 4/`cr`, 5 to 8 | 5 |
| `"sync"` | Sync word, 0 to 255: 0x12 private, 0x34 LoRaWAN, 0x2B Meshtastic | 0x12 |
| `"preamble"` | 6 to 65535 symbols | 8 |
| `"crc"` | Boolean: a CRC on packets sent | true |
| `"iq"` | Boolean: inverted IQ (LoRaWAN downlinks) | false |
| `"boost"` | Boolean: boosted receiver gain, a little more reach for more current | false |
| `"ldro"` | Low data rate optimization: 0 off, 1 on, 2 automatic | 2 |
| `"power"` | -9 to 22 dBm at the chip. Below 500 kHz of bandwidth nothing is sent above -7 (see below) | -7 |
| `"ocp"` | Over-current limit, 20 to 140 mA. Too low cuts the output at high power | 140 |

**Sending is held to what the US allows without a license**, in the firmware,
so an app can't get around it (ADR 0038):

- `freq` at least two bandwidths inside 902-928 MHz: 902.25 to 927.75 at
  125 kHz, 903 to 927 at 500 kHz;
- `power` at most -7 dBm below 500 kHz of bandwidth, any at 500 kHz.

Receiving has no such limits. The power figures count on the 3 dBi antenna
that comes with the cap.

Two radios hear each other only with the same `freq`, `bw`, `sf`, `sync` and
`iq`.

Changes show in the event log (if it is on) as `lora` rows (`"915.000 sf9
bw125 4/5 -7dBm"`), once a run of changes settles, and each time sending
starts as a `lora_tx` row (`lora.status()` counts how they ended).

## GPS receiver

The AT6668 (module ATGM336H-6N) on M5Stack's Cap LoRa-1262, plugged into the
14-pin header (`apps/gpslab`, ADR 0039). `gps` is `nil` on firmware older than
0.22: check `if gps then`. It has its own antenna inside the cap and shares
nothing with the SD card or the LoRa radio. It needs open sky: allow minutes near
a window, and expect nothing deep indoors.

**Only GPS, Galileo and WAAS satellites are used**, because the US asks for a
license to receive any other country's (ADR 0039). The firmware switches GLONASS,
BeiDou and QZSS off at every startup and whenever an app uses the receiver, an app can't send the receiver commands of its own, and a
position made with other satellites anyway is held back.

**A position is private.** Whatever an app writes with `storage.*` is uploaded
if file sync is on, so save one only when the user asks for it.

When the app exits, the receiver's settings go back to what they were; the other
systems stay off until the cap loses power.

| Function | |
|---|---|
| `gps.start()` | Opens the serial line and looks for the receiver in the background, usually about a second (`gps.status().state` says when). Returns `true` or `nil, error` |
| `gps.stop()` | Puts the receiver's settings back and closes the line |
| `gps.status()` | `{state, busy, held, baud, bytes, lines, damaged, blocked, refused, unanswered, first_fix_ms, since_ms}`. `state`: `"off"`, `"searching"`, `"silent"` (nothing answers at any speed; it keeps looking) or `"running"`. `busy`: settings are still being sent. `held`: the position is held back. `lines` and `damaged` count what came in, `blocked` the messages about satellites that are not allowed, `refused` and `unanswered` settings that didn't take. `first_fix_ms` is the time from `gps.start()` or `gps.restart()` to the first fix, `nil` until then; an estimated position (`mode` `"E"`) is none |
| `gps.fix()` | The newest fix, or `nil` if the receiver reported none in the last 3 s: `{seq, valid, held, quality, mode, dims, used, age_ms, ...}`. `seq` goes up with every fix, so it tells a new one. `quality` 0 none, 1 GPS, 2 corrected by WAAS, 6 estimated; `mode` `"A"` on its own, `"D"` corrected, `"E"` estimated: no fix now, the receiver carries on from an earlier one, however old, `"N"` none; `dims` 1 none, 2 (no height) or 3; `used` satellites. Also `pdop`, `hdop`, `vdop`, `time` (`"12:34:56"`) and `date` (`"2026-12-26"`), both UTC, once known. With `valid` also `lat_e7`, `lon_e7` (whole numbers, 1e-7 degrees, about 1 cm: a 32-bit float is off by up to a meter, so subtract these before you divide), `alt` (m above sea level), `geoid` (m), `speed` (m/s), `course` (degrees), `rms`, `err_lat`, `err_lon`, `err_alt` (the receiver's own guess of its error, m, one sigma). Any of them may be missing |
| `gps.sats()` | The satellites in view: `{{sys, id, elev, az, cn0, used}, ...}`, at most 40. `sys` is `"GPS"`, `"Galileo"` or `"WAAS"`; `elev` and `az` in degrees, missing when unknown; `cn0` the signal in dB-Hz, 0 when only expected, not heard; `used` in the fix |
| `gps.line()` | The oldest raw message not taken yet: `text, kind`, or `nil`. `kind` is `"ok"`, `"damaged"` (wrong checksum: only its first letters and its length) or `"sent"` (what the firmware told the receiver). Binary messages read `"BACE <class> <id> <bytes in hex>"`. 20 are kept. Messages about satellites that are not allowed are left out, and so are positions made with them; a position comes only once its satellites are known |
| `gps.set(name, value)` | Changes one setting (below). Returns `true` or `nil, error` (`"out of range"`, `"not started"`, `"no gps module yet"`, `"needs gps or galileo"`, `"the module hasn't said"`, `"min_sats over max_sats"`) |
| `gps.settings()` | Every setting. The last five are the receiver's own and missing until it has said what they are; after a change they are read back |
| `gps.restart(kind)` | `"hot"` (keeps everything it knows), `"warm"` (forgets the orbits) or `"cold"` (forgets everything but its settings). To measure the time to the first fix. Returns `true` or `nil, error` |
| `gps.assist()` | The orbit data option (ADR 0040): `{on, place, satellites, age_min, sent, accepted, why}`. While it is on, the home screen downloads where the GPS satellites are before it opens the app that last used the receiver (at most once an hour), and the firmware gives that, the time and a rough place to the receiver after each start or restart, unless it has a fix already. `place`: a last real fix is known, to a tenth of a degree. `satellites`: with orbits fresh enough to use, downloaded `age_min` minutes ago (missing: none). `sent` and `accepted` count since the last start; `why` says why nothing was sent, `""` otherwise. Needs firmware 0.23: check `if gps.assist then` |
| `gps.assist(on)` | Switches the option on or off. It stays that way after the app closes. Off erases the orbits and the place. Returns `true` or `nil, error` |
| `gps.info()` | What the receiver says about itself, `""` until it has: `{software, hardware, chip, systems, signals, antenna}`. `hardware` ends in its serial number |

| Setting | Values | Default |
|---|---|---|
| `"gps"`, `"galileo"` | Boolean: use these satellites. One has to stay on | true |
| `"waas"` | Boolean: use the FAA's correction satellites | false |
| `"rate"` | Fixes a second: 1, 2, 5 or 10 | 1 |
| `"motion"` | What it expects: 0 portable, 1 still, 2 walking, 3 car, 4 boat, 5 to 7 flying (under 1, 2, 4 g) | 0 |
| `"gsv"` | The satellite list for `gps.sats()`: 0 off, 1 to 9 = with every n-th fix | 1 |
| `"gst"` | The error estimates, the same way | 1 |
| `"vtg"`, `"gll"`, `"zda"` | More raw messages, the same way | 0 |
| `"fix_mode"` | 1 only 2D, 2 only 3D, 3 either | the receiver's |
| `"min_sats"`, `"max_sats"` | Satellites used for a fix, 1 to 50 | the receiver's |
| `"min_cn0"` | The weakest signal used, 0 to 60 dB-Hz | the receiver's |
| `"min_elev"` | The lowest elevation used, 0 to 90 degrees | the receiver's |

Changes show in the event log (if it is on) as `gps` rows (`"gps+gal 1Hz
portable"`), once a run of changes settles; never a position.

## Microphone

The built-in microphone and the ES8311 audio codec behind it (`apps/miclab`,
ADR 0042). `mic` is `nil` on firmware older than 0.24: check `if mic then`. It is
off until `mic.start()`, and off again when the app exits. The 3.5 mm port is an
output only.

**The microphone hears people.** Only `mic.record()` saves sound, in `/mic_clips` on
the SD card, which file sync does not upload. Record only when the user asks for it,
and show that it is recording.

The speaker shares its pins, so only one of them runs at a time: a beep or a clip
stops the microphone, which then needs about a second to come back (`"starting"`).

Levels are in dBFS: 0 is where the codec clips. Loudness in dB SPL is roughly
dBFS + 132 - (gain + scale - 24 + volume), worked out from the datasheets.

| Function | |
|---|---|
| `mic.start()` | Turns the microphone on with the default settings. Returns `true` or `nil, error` (`"no audio codec"`, `"not enough memory"`...). The first sound comes after about a second |
| `mic.stop()` | Turns it off and gives its memory back (about 23 KB). Ends a recording and keeps it |
| `mic.pause(on)` | Off and on again with the same settings. Returns `true` or `nil, error` |
| `mic.set(name, value)` | Changes one setting (below). Returns `true` or `nil, error` (`"out of range"`, `"not started"`, `"recording"`, `"i2c error"`) |
| `mic.settings()` | Every setting |
| `mic.status()` | `{state, silent, lost, name, error}`. `state`: `"off"`, `"starting"`, `"listening"`, `"paused"`, `"recording"` or `"playing"`. `silent`: every sample is the same, so nothing comes from the codec. `lost`: blocks of 512 samples dropped because the app or the SD card was too slow. `name`: the clip recorded or played last. `error`: why it ended early, or why the microphone didn't come back, `""` otherwise. While recording also `ms`, `kb`, `peak` (dBFS) and `clipped` (samples); while playing `ms` and `total_ms` |
| `mic.level()` | What came in since the last call: `{rms, weighted, peak, offset, lo, hi, clipped}`, or `nil` if nothing did. `rms` (without the offset; a full sine is 0), `weighted` (A-weighted, like the ear) and `peak` in dBFS; `offset`, `lo` and `hi` in samples (-32768 to 32767) |
| `mic.wave(count, [every], [still])` | The newest samples, oldest first, as a string of 2 bytes each (`string.unpack("<i2", w, 2 * k - 1)`), or `nil`. `every`: takes one in so many. `count` x `every` is at most 1024. `still` starts it where the wave rises through its middle, so that a drawing stands still |
| `mic.spectrum(bands)` | The loudest frequency in each of 1 to 512 equal parts of 0 to rate / 2, from the newest 1024 samples, as a string of a byte each: dBFS = byte / 2 - 127.5. `nil` before that many came in |
| `mic.tone([from_hz])` | The strongest frequency above `from_hz` (default 60): `hz, dbfs`, or `nil` when none stands out |
| `mic.registers(addr, [count])` | The codec's registers as they are now, a string of 1 to 16 bytes, or `nil, error`. Read only |
| `mic.record()` | Records to a new clip until `mic.record(false)`, at most 10 s. Returns its name or `nil, error` (`"starting"`, `"paused"`, `"busy"`, `"no sd card"`, `"sd card full or not writable"`...) |
| `mic.record(false, [erase])` | Ends it. `erase` true throws it away. Returns `true` or `nil, error` (`"sd card: not erased"`: the clip is still there, under its name) |
| `mic.clips()` | `list, count, kb`. The 20 newest clips: `{name, ms, kb, rate, gain, auto, peak, lost}`. `rate` is 0 if the file can't be read, `gain` all gains together (dB), `auto` automatic gain, `peak` in dBFS. `count` and `kb` are of all clips |
| `mic.envelope([name])` | The outline of a clip, or of the one being recorded: a byte for each 1/234 of 10 s, the peak as in `mic.spectrum()`. `nil` if there is none |
| `mic.play(name, [boost_db])` | Plays a clip, up to 48 dB louder than it was recorded (the file stays as it is). Returns `true` or `nil, error`. `mic.play()` stops |
| `mic.erase(name)` | Erases a clip for good. Returns `true` or `nil, error`. Ask the user first |
| `mic.erase_all()` | Erases every clip. Returns how many or `nil, error` |

| Setting | Values | Default |
|---|---|---|
| `"gain"` | The amplifier: 0 to 30 dB in steps of 3 | 24 |
| `"scale"` | The codec's coarse gain: 0 to 42 dB in steps of 6 | 24 |
| `"volume"` | Its fine gain: -95.5 to 32 dB in steps of 0.5. With `"auto"` on, the most it may use | 0 |
| `"rate"` | Samples a second: 8000, 11025, 16000, 22050, 32000, 44100 or 48000 | 16000 |
| `"low_cut"` | Boolean: the high-pass filter | true |
| `"cut1"`, `"cut2"` | Its two coefficients as the chip takes them, 0 to 31. Its maker doesn't say what they mean in Hz | 12, 10 |
| `"auto"` | Boolean: automatic gain | false |
| `"auto_max"`, `"auto_min"` | The loudest and quietest level it aims for, 0 (-30.1 dB) to 15 (-6 dB) | 11, 7 |
| `"auto_step"` | How slowly it moves: 0.25 dB every 2 << n samples, 0 to 15 | 5 |
| `"gate"` | Mutes what is quieter: -1 off, 0 (-96 dB) to 15 (-30 dB) | -1 |
| `"gate_wait"` | How long it has to be quiet first: (n + 1) x 2048 samples, 0 to 15 | 0 |
| `"low_power"` | Boolean: less current for the amplifier and the converter | false |

Changes show in the event log (if it is on) as `mic` rows, once a run of
changes settles, and each clip as a `mic_clip` row with its length; never what was
heard.

## Network

| Function | |
|---|---|
| `net.connected()` | Wi-Fi up? Always false without a `-- network:` line (Wi-Fi is off) |
| `net.get(url, [max_bytes])` | HTTP(S) GET. Returns `body, status` or `nil, error`. Default limit 32 KB, max 64 KB. HTTPS certificates are checked. `https://` needs `-- network: https` (else `nil, "https not declared"`). Blocks until done (does not count toward the 3 s limit) |

There is no JSON library built in. For small JSON replies, pick out values
with Lua patterns, e.g. `body:match('"temp":%s*(-?[%d.]+)')`.

## Wi-Fi radio settings

For measuring what the radio settings do to signal, speed and drain
(`apps/wifilab`, ADR 0034). Most apps want none of this. `wifi` is `nil` on
firmware older than 0.19: check `if wifi then`. The app needs a `-- network:`
line (without one the radio is off and `wifi.radio(true)` returns
`nil, "network not declared"`).

Everything here is undone when the app exits: if it changed a setting, the
radio is turned off (the driver and its settings go) and the home screen
starts it again with the firmware's own settings. The setters return
`nil, "wi-fi is off"` while the radio is off.

| Function | |
|---|---|
| `wifi.radio(on)` | Radio off, or on (starts joining a saved network in the background; `wifi.info().connected` says when it is in). Returns `true` or `nil, error`: `"network not declared"`, `"no saved network"`, `"cpu below 80 MHz"` (ADR 0033). A restarted radio has the firmware's settings |
| `wifi.tx_power(dbm)` | Highest transmit power, 2 to 21 dBm in steps of 0.25. Returns the value set, or `nil, error` (`"out of range"`). The radio has only 2, 5, 7, 8.5, 11, 13, 14, 15, 16.5, 18 and 20 dBm and rounds down to one of them, so 21 is 20 |
| `wifi.power_save(mode)` | `"none"` (receiver always on), `"min"` (modem sleep, wakes for every DTIM beacon: the firmware's setting) or `"max"` (sleeps for the listen interval). Returns `true` or `nil, error` |
| `wifi.listen_interval(beacons)` | 1 to 100 beacons (a beacon is about 102 ms). Used by `"max"` power save. Sent to the router when joining: call `wifi.reconnect()`. A join by the firmware (another saved network, a lost link) puts back the default, 3 |
| `wifi.protocol(p)` | `"b"`, `"bg"` or `"bgn"` (the default). Takes effect after `wifi.reconnect()` |
| `wifi.bandwidth(mhz)` | 20 or 40 (the default). Takes effect after `wifi.reconnect()`; 40 needs a router that allows it |
| `wifi.reconnect()` | Leaves the network and joins it again with the settings above. Returns `true` or `nil, error` |
| `wifi.info()` | `{on, connected, ...}`. With the radio on also `tx_dbm`, `power_save`, `protocol` (`"other"` if none of the three), `bandwidth`, `listen_interval`; when connected also `ssid`, `rssi` (dBm), `channel`, `link_bw` (20 or 40, what the link uses), `phy` (what the link negotiated: `"b"`, `"g"`, `"n"`, or `"ax"`), `ip`, `gateway`. Always, counted since the app started: `drops` (disconnects, not counting `wifi.reconnect()` or the radio going off), `joins` (connections that got an address), `last_reason` (the last disconnect's 802.11 reason code, 0 if none), `rejoin_ms` (the last time from losing the link, or the radio starting, to having an address again; 0 if none yet) |
| `wifi.scan()` | Starts a scan of every channel without leaving the network. Returns `true` or `nil, error` (`"not connected"`, `"scan running"`). Takes 2 to 3 s |
| `wifi.scan_result()` | The scan's networks, strongest first, at most 16: `{{ssid, rssi, channel}, ...}`. `nil, "running"` until it is done, `nil, "no scan"` if none was started (or the result was already read) |
| `wifi.ping([ip], [timeout_ms])` | One ICMP echo, to the router when no `ip` (`"192.168.1.10"`). Returns the round trip in ms, or `nil, error` (`"timeout"`, `"not connected"`). Default timeout 1000 ms, at most 2000. Blocks |
| `wifi.tcp(host, [port])` | Looks up `host` and opens a TCP connection to it (port 443 by default), then closes it. Returns `dns_ms, connect_ms` or `nil, error`. Blocks up to about 5 s |
| `wifi.download(url, [max_bytes])` | GET `url` (redirects followed), reading up to `max_bytes` (default 256 KB, at most 1 MB) and throwing it away. Returns `{status, bytes, head_ms, body_ms}`: `head_ms` until the headers (DNS, TLS, redirects), `body_ms` for the body. `https://` needs `-- network: https` and about 63 KB of free heap (`sys.heap()`), else `"request failed"`. Follows one redirect at most, else `status` is 302: GitHub's `releases/latest/download/...` needs two, `releases/download/<tag>/...` one. Blocks (does not count toward the 3 s limit): usually 1 to 3 s; the body stops 10 s after the start, and a slow server can hold the request before the body for up to about 15 s (per hop: 2 s to connect, 3 s for TLS, 2.5 s for a reply) |
| `wifi.default()` | Back to the firmware's settings now (the radio restarts if anything changed) |

Changes show in the event log (if it is on) as `wifi_radio` rows (`"tx 8.50
ps max li 10 bgn 20"`), once a run of changes settles, and `wifi_radio`
`"reset"` when the exit restarts the radio.

## ESP-NOW

Short messages straight to other boards with an Espressif chip (ESP32, ESP8266...) over the Wi-Fi radio,
with no router (`apps/espnowlab`, ADR 0052). `espnow` is `nil` on firmware older than 0.27: check
`if espnow then`. The app needs **no** `-- network:` line: Wi-Fi is off when it starts, and
`espnow.start()` turns the radio on without joining a network. Call it first thing, before the app
fills the memory, because the radio needs about 50 KB. With a `-- network:` line, `espnow.start()` leaves
the network (`net.connected()` is then false) until `wifi.radio(true)`.

When the app exits, the radio goes off, and the home screen joins the network again if it wants it.

**Messages are not encrypted**: anyone near with such a chip can read them, and can send some that look like
yours. Check what comes in.

| Function | |
|---|---|
| `espnow.start(channel)` | Radio on, on `channel` (1 to 11). Returns `true` or `nil, error` (`"out of range"`, `"cpu below 80 MHz"`, `"not enough memory"`, `"the radio did not start"`). Both ends must be on the same channel |
| `espnow.stop()` | Radio off |
| `espnow.channel(channel)` | Another channel. Returns `true` or `nil, error` (`"busy"` while messages are on their way: try again in the next frame) |
| `espnow.send(address, data [, rate])` | Sends 1 to 1470 bytes (`espnow.status().max`; boards with the older ESP-NOW 1 take 250) and returns at once. `address` is `"A0:B1:C2:D3:E4:F5"`, or `nil` for everyone on the channel. To one address, the radio tries again until the other one says it has it; to everyone, it sends once. Returns the time it was queued (as `us` below) or `nil, error`: `"busy"` when 4 are on their way, or when the rate changes while one is |
| `espnow.message()` | The oldest message not taken yet: `data, {from, to_all, rssi, noise, rate, channel, us}`, or `nil`. `rssi` and `noise` in dBm; `us` when it came in, in microseconds (32 bits, wraps: subtract two of them). 4 KB of them are kept: call it until `nil` in every frame |
| `espnow.burst(address, head, bytes, ms [, rate])` | For measuring: sends messages of `bytes` bytes one after the other for `ms` (up to 3000) in the background. Each is `head` (up to 32 bytes), its number (2 bytes, low byte first, from 0) and filler. Returns `true` or `nil, error` |
| `espnow.status()` | `{on, channel, address, version, max, sent, acked, failed, received, dropped, bursting, burst_sent, burst_acked, burst_us}`. `address` is this device's own. Since `espnow.start()`: `acked` arrived (or, to everyone, went out), `failed` given up, `dropped` came in while nobody took the ones before. `burst_*` are of the last burst |

`rate` is the speed on the air in Mbit/s, as text: `"1"` (the default, reaches furthest), `"2"`, `"5.5"`,
`"11"`, `"6"`, `"9"`, `"12"`, `"18"`, `"24"`, `"36"`, `"48"`, `"54"`, and for 802.11n `"6.5n"`, `"13n"`, `"19.5n"`,
`"26n"`, `"39n"`, `"52n"`, `"58.5n"`, `"65n"`. The other end hears every rate.

The transmit power is `wifi.tx_power(dbm)`, which works after `espnow.start()` too. Going on and off shows
in the event log (if it is on) as `espnow` rows.

## Encryption and an identity

For talking to other systems (`apps/meshcore`, ADR 0051). Keys, hashes and signatures are strings of
raw bytes, not hex. `crypto` is `nil` on firmware older than 0.28: check `if crypto then`.

| Function | |
|---|---|
| `crypto.sha256(data)` | SHA-256: 32 bytes |
| `crypto.hmac(key, data)` | HMAC-SHA256: 32 bytes |
| `crypto.aes(key, data [, decrypt])` | AES-128 with a key of 16 bytes, each block of 16 on its own (ECB); `data` is a multiple of 16 bytes. Made for formats that need just that, like MeshCore's. Equal blocks look equal in the result, so don't build something new on it |
| `crypto.random(count)` | 1 to 64 random bytes, for what must differ each time. Not for a secret key: with Wi-Fi off the chip's random numbers may be guessable |
| `crypto.new_identity()` | Makes the app its own Ed25519 key pair, in place of the one it had, and returns the public key (32 bytes) or `nil, error`. Needs `lora.start()` first, since the radio's noise goes into it, and takes about half a second |
| `crypto.identity()` | The app's public key, or `nil` if it has none. The secret key stays in the device's flash: never on the SD card, and no app can read it. It is gone after the flash is erased over USB |
| `crypto.sign(data)` | The app's Ed25519 signature of `data`, 64 bytes, or `nil, "no identity"` |
| `crypto.verify(public_key, data, signature)` | Boolean: did the owner of `public_key` sign exactly this? |
| `crypto.shared(public_key)` | The 32-byte secret that only the app and the owner of `public_key` can work out (X25519, with both Ed25519 keys turned into that form), or `nil, error`. The slowest of these: keep the result |

`data` can be 4096 bytes at most. A function returns an error instead of a wrong result.

## Storage (the app's own folder on the SD card)

Each app's data lives in its own folder, `/files_sakura/apps/<name>/` on the SD
card, apart from its code in `/apps/<name>/`, so syncing apps never touches it.
Names are relative to that folder: `"save.txt"`, `"levels/1.txt"`. `..` and
absolute paths are refused.

Data saved by older firmware (before 0.5) sat next to the code and is not moved
or read: an app starts fresh. Move such files by hand if they matter.

Everything under `/files_sakura` is meant to be synced elsewhere and merged, so
never reuse a file name for different data. For files made over and over (logs,
recordings), put `sys.boot` in the name: it only goes up. See ADR 0014.

| Function | |
|---|---|
| `storage.read(name)` | File contents, or `nil` if missing |
| `storage.write(name, text)` | Replace the file; returns true on success |
| `storage.append(name, text)` | Add to the end |
| `storage.exists(name)` | Boolean |

The standard `io` library also works with full paths like `sys.data_dir .. "/file"`.

**Private files.** `private.read`, `private.write`, `private.append` and `private.exists` work the
same way in another folder, `/private_sakura/apps/<name>/`, which **file sync never uploads** (ADR
0051). Use them for what other people wrote or said, and for anything else the user wouldn't expect
to find on GitHub. The files are not encrypted: anyone with the SD card can read them. `private` is
`nil` on firmware older than 0.28: check `if private then`.

## System

| | |
|---|---|
| `sys.millis()` | Milliseconds since power-on |
| `sys.micros()` | Microseconds since power-on, for timing short things. It wraps (32 bits) and can be negative: subtract two readings (`b - a`), which stays right for up to 35 minutes. Its clock is the same at any CPU clock. `nil` on firmware older than 0.18 |
| `sys.sleep(ms)` | Pause up to 1000 ms (prefer `on_frame` timing) |
| `sys.exit()` | Close the app after the current call |
| `sys.battery()` | Battery percent (rough: a straight-line guess from one voltage reading) |
| `sys.battery_mv()` | Battery voltage in millivolts: the newest single reading from the firmware's battery monitor (taken every 10 ms). Measured on this device with Wi-Fi on: about 4120 just after a full charge, 3630 at half, 3420 at 15%, and it shuts off near 2920 (up to about 4200 while charging); jumps by tens of mV, so average several. Values of 0 or over 5000 are bad reads, which can mean the battery is switched off on USB. `nil` on firmware older than this function: check `if sys.battery_mv then` |
| `sys.temp()` | The chip's temperature in degrees C from the ESP32-S3's own sensor (rough; it reads the chip, not the room). `nil` on older firmware: check `if sys.temp then` |
| `sys.memory()` | `used, limit` in bytes for this app (the limit is higher without a `-- network:` line) |
| `sys.heap()` | `free, largest` in bytes: the internal heap the firmware and all of Lua share (not just this app's part), and its largest free block. Compare with `sys.memory()` to see what allocations really cost. `nil` on older firmware: check `if sys.heap then` |
| `sys.version` | Firmware build code, a number like `261129001` (yymmddNNN); bigger is newer |
| `sys.version_name` | Firmware version string, e.g. `"0.2.261129001"`. `nil` on older firmware |
| `sys.app_version` | This app's version string, e.g. `"0.1.261129001"` (`"0.0.0"` if unknown). `nil` on older firmware |
| `sys.app`, `sys.app_dir` | Folder name, and full path of its code `/sd/apps/<name>`. Files put in the app's folder are there too: `io.open(sys.app_dir .. "/help.txt")` reads one |
| `sys.data_dir` | Full path of its data folder, `/sd/files_sakura/apps/<name>` (what `storage` uses). `nil` on older firmware |
| `sys.private_dir` | Full path of its private folder, `/sd/private_sakura/apps/<name>` (what `private` uses). `nil` on firmware older than 0.28 |
| `sys.boot` | Boot number: goes up by one every time the firmware starts, and never goes back, even after a reflash. `nil` on older firmware |
| `sys.utc()` | The time as `"2026-11-29T01:01:00Z"` (UTC), or `nil` if the clock was not set. There is no clock chip: it is set from the internet once Wi-Fi connects (every boot tries, whatever the app declares). `nil` on older firmware |
| `os.clock()`, `os.time()` | Seconds since boot; Unix time (only right if the clock was set) |
| `print(...)` | Goes to the USB serial log |

Also available: `string`, `table`, `math`, `utf8`, `coroutine`, `io`, `require`.
Not available: `os.execute`, `os.exit`, `debug`, loading C modules.

## Adding a new ability

Apps can only use what this file lists. To give apps something new (IR,
the audio codec's output, Bluetooth...), add a C++ function in `firmware/src/runtime/api.cpp`, register
it in `registerAll()`, add a matching stub in `tools/app_sim.lua`, and document
it here. That is a firmware change, so it ships as a firmware update.
