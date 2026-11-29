// Keeps a bad update from bricking the device. PROTECTED: see CLAUDE.md.
//
// How it works: after an over-the-air update the new build boots in a
// "pending" state. If its main loop runs for cfg::kHealthyAfterMs it is marked
// good. If it crashes, hangs, or reboots before that, the ESP32 bootloader goes
// back to the previous build on the next boot, and that version is remembered
// as bad so it is not auto-installed again.
//
// Under the Sakura launcher (launcher_link::present()) the same timer is used,
// but confirming and going back are the launcher's job: see launcher_link.h.
#pragma once
#include <stdint.h>

namespace boot_guard {

void begin();  // first thing in setup()
void tick();   // every loop()

bool isPendingVerify();      // running a fresh build that is not yet confirmed
bool rolledBackThisBoot();   // the last update failed and we went back
uint32_t badVersion();       // version that failed, 0 if none

// Called by the updater right before rebooting into a new build.
void noteAttempt(uint32_t version);

}  // namespace boot_guard
