// File sync: copies /files_sakura to a GitHub repo set on the device, so the
// files can be read elsewhere (by Claude, or any computer). ADR 0025.
//
//   - The repo, branch, folder and token are in
//     /files_sakura/configs/sync.json. The repo name and the token are
//     secrets (device passphrase, ADR 0019): a plain "repo" or "token" typed
//     on a computer is encrypted as soon as the device reads it.
//   - Files go to <folder>/<device>/ in the repo; <device> is "cp-" and the
//     end of the chip's factory MAC, so devices never share paths.
//   - configs/ is not mirrored: wifi.json, sync.json, favorites.txt and
//     recent.txt are uploaded as snapshots in configs/<boot>_<UTC>/, without
//     plain secrets. Nothing else in configs/ leaves the card
//     (passphrase.json above all).
//   - Each sync is one commit. Logs that grow are uploaded whole again; the
//     part already uploaded must be unchanged, or the new copy goes up under
//     another name. Git history keeps every earlier version.
//   - "Sync now" in Settings at any time. Automatic sync (off by default)
//     runs on the home screen every interval_min minutes with the battery
//     above 50% or on USB power, turning Wi-Fi on if needed.
#pragma once

namespace file_sync {

void begin();  // from app_setup()

// From app_loop(): runs an automatic sync when one is due (blocking, with a
// screen; any key stops it). Returns true if it drew on the screen.
bool tick();

// True while an automatic sync is due and waiting for Wi-Fi, so Wi-Fi
// should stay on for it (app/net_policy.cpp).
bool wantsWifi();

// The "File sync" settings screen: sync now, automatic on/off, interval,
// repo, token, branch, folder.
void settings();

// For the device passphrase (system/secrets.h): hold the repo name and the
// token in memory, save them again with the current key (or plain without
// one), and read them again after an unlock or a fresh start.
bool holdSecrets();
bool storeSecrets();
void reloadSecrets();

}  // namespace file_sync
