# Cardputer ADV firmware (self-updating)

Your own firmware for the M5Stack Cardputer ADV. Push code to `main`, GitHub
builds it, and the Cardputer downloads and installs it over Wi-Fi by itself.

```
agent pushes to main ─▶ GitHub Actions builds ─▶ Release vN (firmware.bin, version.txt)
                                                        │
Cardputer checks every 6 h (or press u) ◀───────────────┘
  └─ newer? 10 s countdown ─▶ download ─▶ reboot ─▶ runs 20 s OK? keep : roll back
```

## One-time setup

1. **Create a public GitHub repo** and push this folder to it. (Public, because the
   device downloads releases without a login.)
2. **Wait for the first build.** The Actions tab runs "Build and release firmware";
   when it finishes, the Releases page has `v1` (or similar).
3. **Flash it once over USB.** Download `firmware-full.bin` from that release, then:
   - Slide the Cardputer's power switch to **OFF**, hold the **G0** button, plug in
     USB-C, and let go. It is now in download mode.
   - In Chrome or Edge, open <https://espressif.github.io/esptool-js/>, click
     **Connect**, pick the port, set Flash Address to `0x0`, choose
     `firmware-full.bin`, and click **Program**.
   - Unplug, switch on.
4. **Pick your Wi-Fi** on the device: press the number next to your network
   (or `0` to type the name), type the password, Enter.

From then on you never need the cable again.

## Using it

| Key | What it does |
|---|---|
| `u` | Check for an update now |
| `w` | Change Wi-Fi |
| Any key during the countdown | Postpone an automatic update |
| Hold `r` while switching on | Recovery: reinstall the newest release |

## What happens if an update is broken

- **Crashes, freezes, or reboots in the first 20 seconds:** the device goes back
  to the previous version on its own, shows "Update vN failed", and will not
  auto-install vN again. Push a fix and it moves on to vN+1.
- **Runs but is wrong** (say a bug in your app): push a fix; it arrives at the next
  check, or press `u`. Hold `r` at power-on if the app won't let you press `u`.
- **Anything worse:** flash `firmware-full.bin` over USB as in step 3. The ESP32's
  USB download mode is in ROM and cannot be overwritten.

## Working with coding agents

Agents should read `CLAUDE.md` (and `AGENTS.md` points there). The gist: features
go in `src/app/`, the update system in `src/system/` is off-limits, and every push
to `main` ships. Use pull requests for anything you want to look at first, or put
`[no release]` in a commit message to push without shipping.

## Layout

```
src/main.cpp            boot order + loop (protected)
src/system/             updater, rollback guard, Wi-Fi setup, UI helpers (protected)
src/app/                your app: app_setup(), app_loop(), app_redraw()
partitions.csv          two 3 MB app slots for safe updates (protected)
scripts/version.py      puts the build number and repo name into the firmware
.github/workflows/      build + release pipeline
```

Build locally with `pio run`, flash with `pio run -t upload`, watch logs with
`pio device monitor`.
