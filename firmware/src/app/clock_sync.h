// The clock is set from the internet (SNTP) whenever Wi-Fi is up; there is no
// clock chip, so after a power cycle the time is wrong until then. This tells
// the Wi-Fi policy (net_policy.h) when it may turn Wi-Fi off again.
// The fuller timekeeping module (time zone, last known time in flash) is
// issue #16; it can absorb this file.
#pragma once
#include <stdint.h>

namespace clock_sync {

// Starts SNTP (UTC). Harmless without Wi-Fi: it syncs once Wi-Fi connects.
void begin();

// True once SNTP has set the clock since this boot.
bool syncedThisBoot();

// The clock is right: set by SNTP since this boot, or before a restart, which
// it survives (only losing power stops it).
bool known();

// How many times SNTP has set the clock since boot. Goes up by one per sync,
// so a caller can tell whether a sync happened since it last looked.
uint32_t syncCount();

// Asks SNTP to sync again now (after Wi-Fi reconnects), instead of waiting
// for its hourly poll.
void resync();

}  // namespace clock_sync
