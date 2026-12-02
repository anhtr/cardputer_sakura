# Development setup

Builds and checks run in **WSL Ubuntu**, the same as CI (ubuntu, Python 3.12).
Windows only talks to the device over USB. Why: [ADR 0031](adr/0031-local-dev-in-wsl.md).

## Never upload firmware over USB

`pio run -t upload` (and PlatformIO IDE's Upload button) writes `firmware.bin`
at `0x10000`. That is the **launcher's** slot, so it erases the launcher and its
update and rollback path. Install a local build from the SD card instead (see
below). The repo's VS Code and Claude Code settings leave out or block upload.

## One-time setup

In WSL (Ubuntu 22.04 or later):

```sh
git clone --recursive https://github.com/anhtr/cardputer_sakura.git ~/repos/cardputer_sakura
cd ~/repos/cardputer_sakura
git config user.name "Anh Tran"
git config user.email "22552876+anhtr@users.noreply.github.com"
tools/setup_wsl.sh      # asks for your sudo password
```

The script installs a C/C++ compiler, `gh`, uv, Python 3.12 and PlatformIO,
checks out the launcher submodule, and writes `firmware/compile_commands.json`
for clangd. Keep the clone on the Linux filesystem (`~/...`, not `/mnt/d/...`):
builds are much faster there.

Then open a new shell, run `gh auth login` if needed, and `code .`. VS Code
offers the recommended extensions (WSL, clangd, Lua, Python).

On Windows, for USB:

```powershell
python -m pip install --user pyserial esptool
```

## Everyday commands

All are also VS Code tasks (Terminal > Run Task).

| What | Command |
|---|---|
| Host tests | `uv run -p 3.12 --no-project python -m unittest discover -s tests` |
| Check every app (as CI) | `tools/check_apps.sh` |
| Run one app in the simulator | `build/lua_run tools/app_sim.lua apps/snake` |
| Build the firmware | `pio run -d firmware -e cardputer` |
| Build the launcher | `launcher/build.sh` |
| Refresh clangd's compile DB | `pio run -d firmware -e cardputer -t compiledb` |

The simulator presses random keys and checks the API calls but draws nothing.
To see an app on the screen, merge it to `main` and pick "Check for updates"
in Settings on the device.

## Trying a local firmware build on the device

1. `pio run -d firmware -e cardputer`
2. Copy `firmware/.pio/build/cardputer/firmware.bin` to the SD card. A card in a
   Windows reader shows up in WSL at `/mnt/<letter>`; if it doesn't, run
   `sudo mkdir -p /mnt/e && sudo mount -t drvfs E: /mnt/e`. The
   "Firmware: copy to SD card" task does the copy.
3. Put the card in the Cardputer, power it on, and install the file from the
   SD card in the launcher.

A local build has version `0`, so the next auto-update replaces it with the
latest release.

## Serial log (Windows)

Find the Cardputer's COM port (Device Manager > Ports, or
`[System.IO.Ports.SerialPort]::GetPortNames()`), then:

```powershell
python -m serial.tools.miniterm COM5 115200
```

## Recovery: reflash the launcher

Only needed if the launcher itself is broken. Power off, hold G0, plug in, then
flash a release's `launcher-full.bin` at `0x0`, either with esptool-js in the
browser (see `launcher/README.md`) or:

```powershell
python -m esptool --chip esp32s3 write_flash 0x0 launcher-full.bin
```

Then install Sakura again from the SD card.
