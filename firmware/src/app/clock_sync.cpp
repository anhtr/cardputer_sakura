#include "clock_sync.h"

#include <Arduino.h>
#include <esp_sntp.h>
#include <time.h>

#include "events.h"

namespace clock_sync {

namespace {
volatile uint32_t s_syncs = 0;

// Runs in the network task, after the clock is set.
void onSync(struct timeval *) {
    s_syncs = s_syncs + 1;
    events::log("clock_set");
}
}  // namespace

void begin() {
    sntp_set_time_sync_notification_cb(onSync);
    configTime(0, 0, "pool.ntp.org", "time.google.com");
}

bool syncedThisBoot() { return s_syncs > 0; }

bool known() { return syncedThisBoot() || time(nullptr) > 1700000000; }

uint32_t syncCount() { return s_syncs; }

void resync() {
    if (esp_sntp_enabled()) esp_sntp_restart();
}

}  // namespace clock_sync
