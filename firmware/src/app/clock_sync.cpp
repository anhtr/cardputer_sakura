#include "clock_sync.h"

#include <Arduino.h>
#include <esp_sntp.h>
#include <time.h>

namespace clock_sync {

namespace {
volatile bool s_synced = false;

void onSync(struct timeval *) { s_synced = true; }  // runs in the network task
}  // namespace

void begin() {
    sntp_set_time_sync_notification_cb(onSync);
    configTime(0, 0, "pool.ntp.org", "time.google.com");
}

bool syncedThisBoot() { return s_synced; }

void resync() {
    if (esp_sntp_enabled()) esp_sntp_restart();
}

}  // namespace clock_sync
