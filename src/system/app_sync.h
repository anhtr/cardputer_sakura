// Downloads the Lua apps from the newest GitHub release onto the SD card.
// PROTECTED: see CLAUDE.md.
#pragma once
#include <stdint.h>

namespace app_sync {

// Version of the app bundle last installed on this SD card (0 = never).
uint32_t installedVersion();

// Downloads apps.pak from the latest release and unpacks it into /sd/apps.
// Files in the bundle overwrite the copies on the card; anything else on the
// card (apps you copied over yourself, app data files) is left alone.
// Returns true on success and records `version` as installed.
bool sync(uint32_t version);

}  // namespace app_sync
