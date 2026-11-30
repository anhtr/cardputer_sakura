# 0018. Saved Wi-Fi networks live on the SD card; no Wi-Fi needed at boot

- **Status:** Accepted
- **Date:** 2026-11-30
- **Amends:** ADR 0014 (adds `/files_sakura/configs/`, rewritten in place)

## Context

The one saved network was kept only in flash (NVS), so a reflash that erases
flash lost it, and only one network could be saved: moving between home, a
phone hotspot and work meant typing a password again each time. On first
boot the firmware also stopped at a Wi-Fi picker before the home screen,
although the device is useful offline and the user can set up Wi-Fi later.

## Decision

- **The networks are kept on the SD card** in
  `/files_sakura/configs/wifi.json`, as plain JSON a person can read and edit
  on a computer: `{"networks": [{"ssid": "...", "password": "..."}]}`.
  Other keys are ignored, so hand-edited files with extra fields still load.
  The parser and writer are plain C++ (`src/system/wifi_list.h`), tested on
  the host. The file is written to `wifi.json.tmp` and then swapped in, so a
  power cut does not leave half a file. A file that exists but cannot be
  read is renamed to `wifi_unreadable[_N].json` before the next save, never
  overwritten.
- **Flash still keeps one network**: the last one added or joined from the
  settings screen. It lets a boot without the card connect, and it is merged
  into the card's list when it is missing there (which also moves the
  network saved by older firmware onto the card).
- **Many networks.** With more than one saved, the device scans in the
  background and joins the strongest saved network it sees. If it is not
  connected for 20 s (out of range, or moved), it scans again.
- **No Wi-Fi needed at boot.** The first-boot picker is gone. With nothing
  saved the device starts offline. Networks are added, joined and forgotten
  in Settings > Wi-Fi settings (`w`). "Check for updates" and "Re-download
  apps" open that screen when they cannot connect.
- **Hold Alt to see a password** while typing it. Releasing Alt hides it
  again (`ui::prompt`). Alt types nothing in a password field.
- **Exception to ADR 0014.** `configs/` holds settings that are rewritten in
  place, unlike the rest of `/files_sakura`, where no name is ever reused.

## Consequences

- Wi-Fi survives a reflash and a new card can be prepared on a computer.
- **Risk accepted by the owner:** the passwords are plain text on a removable
  card. Anyone holding the card can read them, and since `/files_sakura` is
  meant to be copied elsewhere and merged (ADR 0014), every copy carries
  them too. Merging `configs/wifi.json` from two copies needs a person: the
  newer file should win.
- A device with no saved network and no card cannot update until the user
  adds a network. That is the same as before, only without the forced screen.
- Two places hold networks (card and flash). The card's list wins. Forgetting
  a network removes it from both, so it does not come back on the next boot.

## Alternatives considered

- **Keep the file outside `/files_sakura`** (e.g. `/sakura_config/`), so
  syncing never carries passwords and ADR 0014 stays unamended. Recommended,
  but the owner chose `/files_sakura/configs/`.
- **Obfuscate or encrypt the passwords.** With the key in the firmware it
  would only hide them from a casual look, and the file could no longer be
  written by hand.
- **Flash only, with a list.** Simple, but lost on a reflash, which is the
  point of the change.
- **Arduino's WiFiMulti.** It blocks while it scans and connects, and boot
  must not wait for Wi-Fi (ADR 0017).
