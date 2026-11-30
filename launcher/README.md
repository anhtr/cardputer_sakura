# Sakura launcher

The launcher is [M5Launcher](https://github.com/bmorcelli/Launcher) (MIT
license) with a few Sakura additions. It sits in its own small flash slot and
starts the Sakura firmware (`firmware/`) as a guest. It installs Sakura
updates, so a bad Sakura build can never break updating.

## How it fits together

```
power on ─▶ M5Launcher's bootloader ─▶ launcher
                                         ├─ update staged on SD? check it, install it, boot it
                                         ├─ new build failed?    put back good.bin, boot it
                                         └─ otherwise            boot screen, then Sakura
Sakura ─▶ "Check for updates" ─▶ download to /sakura/update.bin ─▶ back to the launcher
```

- **The bootloader** comes from M5Launcher's custom Arduino core package. On a
  power-on, or a wake-up from deep sleep, it starts the launcher (its "test"
  slot). On any other restart it starts the selected app. So Sakura returns to
  the launcher with a short deep sleep, and a crash restarts Sakura itself.
- **Sakura always runs under the launcher.** It never writes its own app
  slot, and if it finds no launcher it shows an error screen and stops.
- **A new Sakura build** confirms itself after 20 seconds (`boot_guard`). If it
  crashes or hangs first, it returns to the launcher and says so. The launcher
  then restores `good.bin`, the last build that confirmed itself.
- **Sakura's slot grows as needed.** M5Launcher first creates it just big
  enough for the first install. When an update no longer fits, the launcher
  rebuilds the slot 512 KB bigger than the image (or exactly the image's size
  if flash is tight). It prefers free space away from the current slot, so the
  running build stays intact until the end. It writes and verifies the image
  first, then rewrites the partition table. The ESP32 keeps one copy of that
  table, so a power loss during that fraction of a second needs a USB reflash
  of `launcher-full.bin`. This is an accepted risk on this device (it has a
  battery), and the extra room keeps resizes rare.
- **Nothing is erased before the new file is checked**: size, ESP32-S3 app
  image header, and the SHA-256 Sakura recorded while downloading. The first
  sector is written last, so a power loss mid-write leaves a slot the
  bootloader refuses to start instead of a half-written one. The file stays on
  the SD card until the install is done, so the next power-on simply retries.

## Updating the launcher itself

The launcher updates itself from this repo's releases, only when asked:
Config menu, "Update Launcher". It needs no Sakura (`sakura_selfupdate.cpp`).

1. It connects to Wi-Fi with the Launcher's own saved networks and reads the
   newest release's `version.txt` (`launcher=`, `launcher_name=`,
   `launcher_size=`, `launcher_sha256=`). If that build is newer than its own,
   it asks.
2. It creates a temporary app slot (`launcher_new`) in free flash, downloads
   `launcher.bin` into it, checks the SHA-256 and the image, and restarts
   into it. The old launcher in the launcher slot is still untouched.
3. The new launcher runs from the temporary slot for 15 seconds ("New
   launcher: checking it runs"), with its menu and main loop running and no
   auto-boot. Then it copies itself into the launcher
   slot, removes the temporary slot and restarts into the launcher slot,
   which says "Launcher updated" and sets the boot selection back to the app
   chosen before (usually Sakura).

If the new launcher crashes or hangs before the copy, switch the device off
and on: a power-on starts the launcher slot, where the old launcher still is.
It removes the temporary slot, puts the boot selection back and reports the
failure. A power loss during the copy is retried on the next start. A new
launcher that passes the 15 seconds but is broken later needs USB. Each
update rewrites the partition table twice (add and remove the temporary
slot), with the same brief power-loss risk as a Sakura slot resize.

Upstream's own self-copy at startup (`partitionCrawler()`) is switched off by
`0002-sakura-launcher-self-update.patch`; `sakuraLauncherBoot()` calls it
only for a launcher started from another slot some other way.

NVS namespace `sakura_l` (separate from Sakura's, so it keeps working
without Sakura): `pend` (u32, build being installed), `tmp` (u32, address of
the temporary slot), `prev` (string, app to boot afterwards), `lastfail`
(u32, last build whose update failed).

## The contract between the two sides

`launcher/sakura/sakura_handoff.cpp` (launcher) and
`firmware/src/system/launcher_link.cpp` (Sakura) must agree on these. The host
test `tests/test_launcher_contract.py` checks that both files use the same names.

NVS namespace `sakura`:

| Key | Type | Written by | Meaning |
|---|---|---|---|
| `label` | string | Sakura, every boot | label of Sakura's app slot |
| `pend` | u32 | Sakura sets, launcher clears | build waiting in `update.bin` |
| `inst` | u32 | launcher | build it last installed |
| `ok` | u32 | Sakura | build that confirmed itself |
| `tries` | u8 | launcher (Sakura resets) | power-ons of `inst` while unconfirmed (gives up at 3) |
| `fail` | u8 | Sakura sets, launcher clears | the unconfirmed build crashed or hung |
| `bad` | u32 | launcher | build that failed; Sakura won't auto-install it again |
| `rb` | u8 | launcher sets, Sakura clears | "went back to the previous build" message |

SD card, folder `/sakura/`: `update.bin` + `update.txt` (staged by Sakura),
`current.bin` + `current.txt` (installed, not yet confirmed), `good.bin` +
`good.txt` (last confirmed build). Each `.txt` holds `build=`, `name=`,
`size=` and `sha256=` lines.

The Launcher settings "DeepSleep starts Launcher" (on by default) and "GPIO on
boot starts Launcher" (off by default) decide whether a wake-up reaches the
launcher. Sakura checks them and asks for a power-off and on when they would
block it.

## Flash layout

`launcher/partitions.csv` replaces upstream's 8 MB table: NVS, otadata, the
launcher's own slot (`app0`, 1.75 MB at 0x10000) and the crash-dump area at
the very end of flash. Everything between is free space that the launcher
hands out to Sakura and to other firmwares installed through its menu.

To give the launcher more room, raise `app0`'s size there. CI checks the
launcher against that number. On the device this needs a USB reflash of
`launcher-full.bin`. That image covers the NVS area with blank bytes, so the
reflash writes the new table and also clears saved settings: Wi-Fi, the
Launcher's settings and Sakura's install records. Afterwards, install Sakura
again from the SD card and set up Wi-Fi again. `/sakura/good.bin` on the card
is kept, but the launcher only trusts it again after the next update confirms
itself.

## First install (USB, once per device)

1. Flash `launcher-full.bin` from a release at offset `0x0` (same steps as the
   main README: power off, hold G0, plug in, esptool-js).
2. Copy that release's `firmware.bin` to the SD card.
3. In the launcher, open the SD card, pick `firmware.bin` and install it.
4. Sakura starts. From then on it updates itself through the launcher. Its
   first automatic update also creates `good.bin`, so rollback works from the
   second update on.

## Building

```
git submodule update --init --recursive launcher/upstream
launcher/build.sh            # needs PlatformIO; output in launcher/.build/out/
```

`build.sh` never edits `launcher/upstream`. It copies the pinned commit into
`launcher/.build/tree`, applies `patches/*.patch`, adds `sakura/` as
`src/sakura/` and `sakura.ini` as `boards/sakura.ini` (env `sakura-cardputer`),
and builds there.

## Our changes to upstream

Keep this list short. New code goes in `sakura/`; upstream files only get
small hooks, marked `#ifdef SAKURA`.

| Patch | Upstream file | What |
|---|---|---|
| `0001-sakura-boot-hook.patch` | `src/main.cpp` | calls `sakuraBootHook()` in `setup()`, after the SD card and the display are up and before the boot screen |
| `0002-sakura-launcher-self-update.patch` | `src/main.cpp`, `src/settings.cpp` | calls `sakuraLauncherBoot()` before `sakuraBootHook()`, skips upstream's `partitionCrawler()` call (ours runs it when needed), adds "Update Launcher" to the Config menu |

Not patches but also ours: `sakura.ini` (build env, adds `-DSAKURA`, selects
our partition table and adds our version script), `partitions.csv` (copied in
as `support_files/sakura_8Mb.csv`) and `sakura_version.py` (injects the
launcher's build code, name and update repo).

## Updating upstream

1. `cd launcher/upstream && git fetch --tags && git checkout <new tag>`
2. `launcher/build.sh`. If a patch no longer applies, redo that small change
   by hand against the new upstream file and regenerate the patch with
   `git diff` in `launcher/.build/tree`.
3. Check that the upstream functions `sakura_handoff.cpp` calls still exist
   and behave the same: `setupSdCard`, `launcherBootAppByLabel`,
   `displayRedStripe`, `displayError`, `progressHandler`, `bootToApp`, the
   partition-table functions (`launcherPartitionReadCurrent`,
   `launcherPartitionFindByLabel`, `launcherPartitionFindFreeRange`,
   `launcherPartitionRemoveEntryByOffset`, `launcherPartitionAdd`,
   `launcherPartitionWriteGeneratedTable`, `launcherPartitionCreateOtaApp`,
   `launcherPartitionSetOtaBoot`), the self-copy helpers
   (`partitionCrawler`, `launcherUpdateErasePartition`,
   `launcherUpdateCopyPartition`, `launcherUpdateRepairPartitionTable`),
   `ensureWifiConnected`, `launcherHttpGetToString`, `launcherHttpGetStream`,
   `settings_menu()`'s option list, and the
   bootloader rule above (it lives in `bmorcelli/myLibBuilder`, branch
   `launcher_keyboot`).
4. Commit the new submodule pointer and any patch changes together, then test
   on a device: an update, a failed update, and a power loss mid-install.
