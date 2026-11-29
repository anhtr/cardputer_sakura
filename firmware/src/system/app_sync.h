// Downloads the Lua apps from the newest GitHub release onto the SD card.
// PROTECTED: see CLAUDE.md.
#pragma once
#include <Arduino.h>
#include <stdint.h>

namespace app_sync {

// Build code of the app bundle last installed on this SD card (0 = never).
uint32_t installedVersion();

// Full version of that bundle, e.g. "0.1.261129001" (the build code for
// bundles from before version names; empty if never installed).
String installedName();

// Full version of one app, from <app>/version.txt (empty if unknown).
String appVersion(const String &folder);

// Downloads apps.pak from the latest release and unpacks it into /sd/apps.
// Files in the bundle overwrite the copies on the card; anything else on the
// card (apps you copied over yourself, app data files) is left alone.
// Returns true on success and records `version` (and `name`) as installed.
bool sync(uint32_t version, const String &name);

}  // namespace app_sync
