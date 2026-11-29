#include "boot_guard.h"

#include <Arduino.h>
#include <esp_timer.h>

#include "config.h"
#include "launcher_link.h"

namespace boot_guard {

namespace {
bool s_pending    = false;
bool s_rolledBack = false;
uint32_t s_bad    = 0;
esp_timer_handle_t s_watchdog = nullptr;

void onWatchdog(void *) {
    // Still unconfirmed: hung. Go back; the launcher restores good.bin.
    launcher_link::returnToLauncher(true);
}

void startWatchdog() {
    esp_timer_create_args_t args = {};
    args.callback = &onWatchdog;
    args.name     = "boot_guard";
    if (esp_timer_create(&args, &s_watchdog) == ESP_OK) {
        esp_timer_start_once(s_watchdog, (uint64_t)cfg::kBootWatchdogMs * 1000ULL);
    }
}
}  // namespace

void begin() {
    launcher_link::begin();  // returns to the launcher if we just crashed
    s_pending    = launcher_link::isUnconfirmed();
    s_bad        = launcher_link::badVersion();
    s_rolledBack = launcher_link::rolledBackThisBoot();
    if (s_pending) startWatchdog();
}

void tick() {
    if (!s_pending || millis() < cfg::kHealthyAfterMs) return;
    if (s_watchdog) {
        esp_timer_stop(s_watchdog);
        esp_timer_delete(s_watchdog);
        s_watchdog = nullptr;
    }
    s_pending = false;
    launcher_link::confirm();
}

bool isPendingVerify() { return s_pending; }
bool rolledBackThisBoot() { return s_rolledBack; }
uint32_t badVersion() { return s_bad; }

}  // namespace boot_guard
