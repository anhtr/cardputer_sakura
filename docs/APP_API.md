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
shows "Connecting to Wi-Fi..." first (up to 12 s; Fn+` skips). If that fails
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

- **Fn + `** (Esc) always closes the app. Apps never see it.
- A **single click on G0** turns the screen off. The app is not told and keeps
  running (`on_frame` still runs, drawing still works, and the latest frame
  shows when the screen comes back on), but it gets **no keys**: `on_key` is
  not called and `keys.down()` returns false. Any key or G0 turns the screen
  back on, once it has been off for 1 second; that press is not passed on
  either, nor is anything pressed in the first second after it comes back on. To keep some keys working with the screen off (a music player's
  volume, say), list them with `screen.off_keys()`.
- One call may not run longer than **3 seconds**, or the app is stopped with
  "app froze". Do long work in small pieces across `on_frame` calls.
- An app gets roughly **120 KB** of memory (it depends on what the system is using). Running out raises "not enough memory".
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
| `screen.buffered(on)` | `true`: draw off-screen, then `screen.show()` puts the frame up at once (no flicker, good for games; uses 32 KB, colors slightly reduced). Returns false if there was no memory |
| `screen.show()` | Push the off-screen frame (only when buffered) |
| `screen.brightness(0..255)` | Backlight; restored when the app exits. While the screen is off (G0), the level is kept for when it comes back on. Below 255 it also dims or cuts the LED's power once the app uses `led.*` (see LED) |
| `screen.off_keys({names})` | Keys that still reach the app while the screen is off (G0), without turning it on. Names as in `keys.down()`, e.g. `{"up", "down", "enter"}`; `"up"` means the `;` key it is printed on. Replaces the earlier list; `nil` or `{}` clears it; cleared when the app exits. `nil` on firmware older than this function |

## Sound

| Function | |
|---|---|
| `sound.tone(freq_hz, [ms])` | Beep (default 100 ms) |
| `sound.volume(0..255)` | Speaker volume |
| `sound.stop()` | Silence |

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
| `led.brightness(0..255)` | Scales the color. Starts at 64 for every app. The curve is squared (output = color x ((level + 1) / 256)^2), so 64 is about 1/16 of full, 128 about 1/4; low levels lose color detail |

`led.brightness()` is not a hardware setting: the LED only takes a 0..255 value
per chip (red, green, blue; there is no white chip), and brightness just scales
those values down before they are sent, losing resolution (at 64, about 17
levels per chip). For exact control, call `led.brightness(255)` once and dim
with the `led.set()` values themselves, as `apps/led` does.

Each call updates the LED right away and is cheap enough for every `on_frame`,
so patterns (blink, breathe, rainbow) are done in Lua. See `apps/led`.

## Network

| Function | |
|---|---|
| `net.connected()` | Wi-Fi up? Always false without a `-- network:` line (Wi-Fi is off) |
| `net.get(url, [max_bytes])` | HTTP(S) GET. Returns `body, status` or `nil, error`. Default limit 32 KB, max 64 KB. HTTPS certificates are checked. `https://` needs `-- network: https` (else `nil, "https not declared"`). Blocks until done (does not count toward the 3 s limit) |

There is no JSON library built in. For small JSON replies, pick out values
with Lua patterns, e.g. `body:match('"temp":%s*(-?[%d.]+)')`.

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

## System

| | |
|---|---|
| `sys.millis()` | Milliseconds since power-on |
| `sys.sleep(ms)` | Pause up to 1000 ms (prefer `on_frame` timing) |
| `sys.exit()` | Close the app after the current call |
| `sys.battery()` | Battery percent (rough: a straight-line guess from one voltage reading) |
| `sys.battery_mv()` | Battery voltage in millivolts: the newest single reading from the firmware's battery monitor (taken every 10 ms). Measured on this device with Wi-Fi on: about 4120 just after a full charge, 3630 at half, 3420 at 15%, and it shuts off near 2920 (up to about 4200 while charging); jumps by tens of mV, so average several. Values of 0 or over 5000 are bad reads, which can mean the battery is switched off on USB. `nil` on firmware older than this function: check `if sys.battery_mv then` |
| `sys.memory()` | `used, limit` in bytes for this app (the limit is higher without a `-- network:` line) |
| `sys.heap()` | `free, largest` in bytes: the internal heap the firmware and all of Lua share (not just this app's part), and its largest free block. Compare with `sys.memory()` to see what allocations really cost. `nil` on older firmware: check `if sys.heap then` |
| `sys.version` | Firmware build code, a number like `261129001` (yymmddNNN); bigger is newer |
| `sys.version_name` | Firmware version string, e.g. `"0.2.261129001"`. `nil` on older firmware |
| `sys.app_version` | This app's version string, e.g. `"0.1.261129001"` (`"0.0.0"` if unknown). `nil` on older firmware |
| `sys.app`, `sys.app_dir` | Folder name, and full path of its code `/sd/apps/<name>` |
| `sys.data_dir` | Full path of its data folder, `/sd/files_sakura/apps/<name>` (what `storage` uses). `nil` on older firmware |
| `sys.boot` | Boot number: goes up by one every time the firmware starts, and never goes back, even after a reflash. `nil` on older firmware |
| `sys.utc()` | The time as `"2026-11-29T01:01:00Z"` (UTC), or `nil` if the clock was not set. There is no clock chip: it is set from the internet once Wi-Fi connects (every boot tries, whatever the app declares). `nil` on older firmware |
| `os.clock()`, `os.time()` | Seconds since boot; Unix time (only right if the clock was set) |
| `print(...)` | Goes to the USB serial log |

Also available: `string`, `table`, `math`, `utf8`, `coroutine`, `io`, `require`.
Not available: `os.execute`, `os.exit`, `debug`, loading C modules.

## Adding a new ability

Apps can only use what this file lists. To give apps something new (IR,
the IMU, Bluetooth...), add a C++ function in `firmware/src/runtime/api.cpp`, register
it in `registerAll()`, add a matching stub in `tools/app_sim.lua`, and document
it here. That is a firmware change, so it ships as a firmware update.
