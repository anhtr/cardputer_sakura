// Sakura additions to M5Launcher: installs Sakura firmware updates that the
// Sakura guest left on the SD card, and puts back the last good build when a
// new one fails to start. Called once from setup() (see patches/).
//
// The contract with the guest (firmware/src/system/launcher_link.cpp) is the
// NVS namespace and SD files described in launcher/README.md. Keep both sides
// in sync.
#pragma once

// Runs after the SD card and the display are up, before the boot screen.
// Returns normally when there is nothing to do. Reboots into Sakura after a
// successful install. Sets bootToApp = false (for this boot only) when the
// Sakura build failed and nothing could be restored, so the Launcher menu
// shows instead of booting the broken build again.
void sakuraBootHook();
