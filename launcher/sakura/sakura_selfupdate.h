// The launcher updating itself from this repo's GitHub Releases, without
// Sakura. Started by hand from the Launcher's Config menu ("Update Launcher").
//
// 1. sakuraLauncherUpdateMenu(): connects to Wi-Fi, reads the newest
//    release's version.txt (launcher=, launcher_name=, launcher_size=,
//    launcher_sha256=), asks, then downloads launcher.bin into a temporary
//    app slot in free flash, checks its SHA-256 and image, and boots it.
// 2. sakuraLauncherBoot(), new launcher running from that temporary slot:
//    stays in its menu (no auto-boot) and, from a background task, waits
//    kHealthyMs with setup() done and the main loop running, so a build that
//    crashes or hangs never replaces the old one. Then it copies itself into
//    the launcher slot, removes the temporary slot and restarts into it.
// 3. sakuraLauncherBoot(), launcher slot: if the update is done, says so and
//    points the boot selection back at the app that was selected before
//    (usually Sakura). If instead the old launcher is still here (the new one
//    failed, and a power-off/on came back here), it removes the temporary
//    slot, puts the boot selection back and reports the failure.
//
// Its NVS namespace is "sakura_l", separate from Sakura's, so the launcher
// keeps working if Sakura is ever removed. See launcher/README.md.
#pragma once

// Early in setup(), after the display and SD card are up. May not return
// (restarts) while an update is in progress.
void sakuraLauncherBoot();

// The "Update Launcher" menu item.
void sakuraLauncherUpdateMenu();
