// Talks to the Sakura launcher (M5Launcher plus launcher/sakura/) when this
// firmware runs as its guest. PROTECTED: see CLAUDE.md.
//
// Under the launcher this firmware never writes its own app slot. To update,
// it downloads the new build to the SD card, records it in NVS and returns to
// the launcher, which checks and installs it. A fresh build confirms itself
// after cfg::kHealthyAfterMs; if it crashes or hangs first it returns to the
// launcher, which puts back the last good build. The NVS keys and SD files
// are listed in launcher/README.md; keep this file and
// launcher/sakura/sakura_handoff.cpp in sync.
//
// Without the launcher (the old two-slot layout) present() is false and the
// firmware updates itself as before (updater.cpp, boot_guard.cpp).
#pragma once
#include <Arduino.h>
#include <stdint.h>

namespace launcher_link {

// True if the launcher is installed: the partition table has a "test" app
// slot (where M5Launcher lives) and this firmware is not running from it.
bool present();

// First thing in setup() under the launcher. Records which slot this build
// runs from, and returns to the launcher at once if an unconfirmed build is
// starting again after a crash.
void begin();

bool isUnconfirmed();    // installed by the launcher, not confirmed yet
void confirm();          // this build runs fine: keep it as the good build
uint32_t badVersion();   // build the launcher gave up on, 0 if none
bool rolledBackThisBoot();

// Why returning to the launcher would not work right now (a Launcher setting
// makes it ignore wake-ups), or an empty string if it would.
String handoffBlocker();

// Restarts into the launcher. With failed = true the launcher treats the
// current unconfirmed build as broken.
[[noreturn]] void returnToLauncher(bool failed);

// Staging an update on the SD card. begin opens /sakura/update.bin, write
// appends to it, finish checks it and records it as pending. The caller then
// calls returnToLauncher(false).
bool stageBegin(size_t size);
bool stageWrite(const uint8_t *data, size_t len);
bool stageFinish(uint32_t build, const String &name);
void stageAbort();

}  // namespace launcher_link
