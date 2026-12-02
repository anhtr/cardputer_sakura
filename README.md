# Cardputer ADV firmware: app launcher that updates itself

Your own firmware for the M5Stack Cardputer ADV. It boots into a home screen
that lists **Lua apps on the microSD card** (as many as fit). It runs as a
guest of a small launcher ([M5Launcher](https://github.com/bmorcelli/Launcher)
plus our additions, in `launcher/`), which installs firmware updates and puts
back the last good build if one fails. Push to `main`, and
GitHub checks and packs the apps, builds the firmware, and publishes a
release. The Cardputer copies new apps to its SD card and installs new firmware
over Wi-Fi by itself.

```
agent pushes to main ─▶ CI: compile + test apps, build firmware ─▶ Release
                                    (apps.pak, firmware.bin, version.txt)
Cardputer checks every 6 h, or "Check for updates" ◀──┘
  ├─ apps changed?     download apps.pak ─▶ unpack to /sd/apps   (no reboot)
  └─ firmware changed? 10 s countdown ─▶ download to SD ─▶ launcher checks + installs
                         ─▶ reboot ─▶ 20 s OK? keep : launcher restores the last good build
```

## One-time setup

1. **Create a public GitHub repo** and push this folder to it. (Public, because the
   device downloads releases without a login.)
2. **Wait for the first build** in the Actions tab ("Build and release"). The
   Releases page then has `Build 1` (or similar).
3. **Put a microSD card in** the Cardputer (FAT32).
4. **Flash the launcher once over USB.** Download `launcher-full.bin` and
   `firmware.bin` from that release, then:
   - Slide the power switch to **OFF**, hold the **G0** button, plug in USB-C,
     and let go. It is now in download mode.
   - In Chrome or Edge, open <https://espressif.github.io/esptool-js/>, click
     **Connect**, pick the port, set Flash Address to `0x0`, choose
     `launcher-full.bin`, and click **Program**.
   - Unplug, copy `firmware.bin` to the SD card, switch on.
   - In the launcher, open the SD card, pick `firmware.bin` and install it.
5. **Add your Wi-Fi** on the device: open Settings > Wi-Fi
   settings, pick "+ Add a network", press the number next to your network
   (or `0` to type the name), type the password, Enter. Hold Alt to see
   what you typed, or double-click Alt to keep it shown. Then pick Settings >
   Check for updates to download the apps. Networks are saved on the SD card in
   `/files_sakura/configs/wifi.json`, so they survive a reflash (you can also
   write that file on a computer). Several networks can be saved; the device
   joins the strongest one in range.
6. **Set a device passphrase** (Settings > Device passphrase) so the
   passwords on the card are encrypted. You type it once per device; after a
   reflash, type it again to unlock them. Use a long one: anyone with a copy
   of the card can try guesses.

From then on you never need the cable again.

## Using it

| Key | What it does |
|---|---|
| `;` `.` `,` `/` | Move up, down, left and right on the home screen (up and down in lists) |
| Enter | Open the tile, app or menu item |
| Any letter or digit | Search the apps by name (on the home screen) |
| **Alt + letter** | Open a tile; hold Alt to see each tile's letter |
| Tab | Add or remove the selected app from Favorites |
| **Esc** (Fn + `, or ` alone) | Back to the home screen, also from search (Del erases a letter there) |
| **Fn + `** | Leave the running app |
| **G0** (one click) | Screen off; the app keeps running but gets no keys. Any key or G0 turns it back on (after 1 s); presses in the first second after that are ignored |
| Any key during the countdown | Postpone a firmware update |
| Switch off and on | Start the launcher (Enter there opens its menu) |
| "Back to launcher" | Same, from the home screen |

Apps can also be added by hand: copy a folder with a `main.lua` into
`/apps/` on the SD card. Synced apps overwrite files with the same names but
leave everything else alone.

## Writing apps

Each app is `apps/<name>/main.lua`. The full API is in
[docs/APP_API.md](docs/APP_API.md); `apps/hello`, `apps/snake` and `apps/notes`
are examples. A minimal app:

```lua
-- Counter
local n = 0
function on_key(k)
  n = n + 1
  screen.clear()
  screen.text(10, 50, "Pressed " .. n .. " keys", screen.GREEN, 2)
end
```

`tools/check_apps.sh` compiles every app to bytecode and runs each in a
simulator with random key presses. CI runs it too, so a broken app never ships.

## What happens if something is broken

- **An app crashes:** it shows the error and line number, then goes back to the home screen.
- **New firmware crashes, freezes, or reboots in its first 20 seconds:** the
  launcher puts back the last good build from the SD card and won't
  auto-install that version again. Push a fix and it moves on.
- **The firmware is broken in a way that boots fine:** switch off and on, press
  Enter in the launcher, and install a `firmware.bin` from the SD card.
- **Updating the launcher:** in the launcher's Config menu, pick "Update
  Launcher". It only updates when you ask, and keeps the old launcher until
  the new one has run for 15 seconds.
- **Anything worse:** flash `launcher-full.bin` over USB as in step 4. The ESP32's
  USB download mode is in ROM and cannot be overwritten.

## Working with coding agents

Agents should read `CLAUDE.md` (and `AGENTS.md` points there). The gist: features
are Lua apps in `apps/`, the update system is off-limits, and every push to
`main` that passes CI ships. Use pull requests for anything you want to look at
first, or put `[no release]` in a commit message to push without shipping.

## Layout

```
apps/                     Lua apps (one folder each)
docs/APP_API.md           what apps can do
docs/adr/                 architecture decision records: what was decided and why
firmware/                 the firmware (PlatformIO project)
  src/app/                home screen
  src/runtime/            Lua runtime (lua_host.cpp) and app API (api.cpp)
  src/system/             updater, app sync, rollback guard, launcher link, Wi-Fi, SD (protected)
  src/main.cpp            boot order (protected)
  lib/lua/                Lua 5.4.7, MIT license
launcher/                 the launcher (see launcher/README.md)
  upstream/               M5Launcher, pinned submodule (never edited)
  sakura/, patches/       our additions (protected)
tools/                    app compiler, packer, simulator, check script
tests/                    host tests
.github/workflows/        build + release pipeline
```

Clone with `git clone --recursive` (or run `git submodule update --init
--recursive`). Build the firmware with `pio run -d firmware`, the launcher with
`launcher/build.sh`. Setting up a machine, trying a local build on the device
and reading the serial log: [docs/DEV_SETUP.md](docs/DEV_SETUP.md).
