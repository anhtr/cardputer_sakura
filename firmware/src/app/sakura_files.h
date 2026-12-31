// Where Sakura keeps the files it makes on the SD card (ADR 0014).
//
//   /files_sakura/logs/boot_count.txt         the boot counter (below)
//   /files_sakura/logs/device/                device logs, one file per boot
//   /files_sakura/logs/memory/                memory reports, one file per run
//   /files_sakura/logs/events/                event logs, one file per boot
//   /files_sakura/apps/<app>/                 each app's own files
//   /files_sakura/configs/wifi.json           saved Wi-Fi networks (ADR 0018;
//                                             rewritten in place)
//   /files_sakura/configs/passphrase.json     device passphrase salt and check
//                                             (ADR 0019; never the key)
//   /files_sakura/configs/sync.json           file sync settings (ADR 0025)
//   /files_sakura/configs/sync_state/         what file sync has uploaded
//   /files_sakura/configs/favorites.txt       favorite apps, one folder per
//                                             line (ADR 0029; rewritten)
//   /files_sakura/configs/recent.txt          the last apps opened (same)
//
// Goal: no two files with the same name are ever made, so the folder can be
// synced elsewhere and merged without losing anything. Files that are made
// over and over (logs) carry the boot number, which only goes up, even
// across a reflash (it is kept on the card as well as in flash).
//
// Not in here: the app code (/apps, replaced by app sync), the firmware files
// shared with the launcher (/sakura) and downloads that can be fetched again
// (/sakura_cache, ADR 0040). Those are copies, not data made on the device.
// The microphone's recordings (/mic_clips, ADR 0042) are, and stay out of here
// so that file sync never uploads them. The same goes for what an app keeps with
// private.* (ADR 0051): /private_sakura/apps/<app>/.
#pragma once
#include <Arduino.h>

namespace sakura_files {

// Arduino SD paths.
constexpr const char *kRoot        = "/files_sakura";
constexpr const char *kLogs        = "/files_sakura/logs";
constexpr const char *kDeviceLogs  = "/files_sakura/logs/device";
constexpr const char *kMemoryLogs  = "/files_sakura/logs/memory";
constexpr const char *kEventLogs   = "/files_sakura/logs/events";
constexpr const char *kApps        = "/files_sakura/apps";
constexpr const char *kPrivateApps = "/private_sakura/apps";  // never synced
constexpr const char *kBootCount   = "/files_sakura/logs/boot_count.txt";
// Settings kept on the card. Unlike everything else here, these files are
// rewritten in place (ADR 0018). The Wi-Fi file itself is handled by
// src/system/wifi_setup.cpp.
constexpr const char *kConfigs     = "/files_sakura/configs";

// Counts this boot. Call once, early, after the SD card is mounted.
void countBoot();

// This boot's number. If there was no card at boot, this checks the card the
// first time it is called with one, so the number still goes past any boot
// recorded there.
uint32_t bootNumber();

// The folder for an app's own files (an Arduino SD path).
String appDir(const String &folder);
// The one for files that stay on the card (private.*, ADR 0051).
String privateDir(const String &folder);

// `base` + `ext` if no such file exists yet, else `base` + "_2" + `ext`, and
// so on: never the name of a file that is already there.
String freshName(const String &base, const char *ext);

}  // namespace sakura_files
