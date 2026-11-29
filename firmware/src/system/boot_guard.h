// Keeps a bad update from sticking. PROTECTED: see CLAUDE.md.
//
// How it works: the launcher installs a new build and boots it "unconfirmed".
// If its main loop runs for cfg::kHealthyAfterMs it confirms itself and
// becomes the launcher's good build. If it hangs until cfg::kBootWatchdogMs,
// or crashes and restarts before confirming, it goes back to the launcher,
// which puts back the last good build and won't auto-install this one again.
// The confirming and the way back are in launcher_link.h.
#pragma once
#include <stdint.h>

namespace boot_guard {

void begin();  // first thing in setup()
void tick();   // every loop()

bool isPendingVerify();      // running a fresh build that is not yet confirmed
bool rolledBackThisBoot();   // the last update failed and we went back
uint32_t badVersion();       // version that failed, 0 if none

}  // namespace boot_guard
