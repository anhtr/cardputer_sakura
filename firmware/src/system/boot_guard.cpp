#include "boot_guard.h"

#include <Arduino.h>
#include <Preferences.h>
#include <esp_ota_ops.h>
#include <esp_timer.h>

#include "config.h"
#include "launcher_link.h"

// Tell the Arduino core not to auto-confirm a new build at startup; we confirm
// it ourselves once it has proven it runs.
extern "C" bool verifyRollbackLater() { return true; }

namespace boot_guard {

namespace {
bool s_pending    = false;
bool s_rolledBack = false;
uint32_t s_bad    = 0;
esp_timer_handle_t s_watchdog = nullptr;

bool s_launcher   = false;  // running as the launcher's guest

void onWatchdog(void *) {
    // Still unconfirmed. Standalone: reboot so the bootloader restores the
    // previous build. Under the launcher: go back to it; it restores good.bin.
    if (s_launcher) launcher_link::returnToLauncher(true);
    esp_restart();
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
    if (launcher_link::present()) {
        // The launcher installed this build and checks it; see launcher_link.h.
        s_launcher = true;
        launcher_link::begin();  // returns to the launcher if we just crashed
        s_pending    = launcher_link::isUnconfirmed();
        s_bad        = launcher_link::badVersion();
        s_rolledBack = launcher_link::rolledBackThisBoot();
        if (s_pending) startWatchdog();
        return;
    }

    const esp_partition_t *running = esp_ota_get_running_partition();
    esp_ota_img_states_t state;
    s_pending = esp_ota_get_state_partition(running, &state) == ESP_OK &&
                state == ESP_OTA_IMG_PENDING_VERIFY;

    Preferences p;
    p.begin("bootguard", false);
    uint32_t attempt = p.getUInt("attempt", 0);
    s_bad            = p.getUInt("bad", 0);

    if (attempt != 0 && attempt != (uint32_t)FW_VERSION) {
        // We tried to install `attempt` but are running something else: rolled back.
        s_rolledBack = true;
        s_bad        = attempt;
        p.putUInt("bad", s_bad);
        p.putUInt("attempt", 0);
    }
    if (s_bad != 0 && (uint32_t)FW_VERSION >= s_bad) {
        // Running the "bad" version or newer (e.g. flashed over USB): forget it.
        s_bad = 0;
        p.putUInt("bad", 0);
    }
    p.end();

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
    if (s_launcher) {
        launcher_link::confirm();
        return;
    }
    esp_ota_mark_app_valid_cancel_rollback();
    Preferences p;
    p.begin("bootguard", false);
    p.putUInt("attempt", 0);
    p.end();
}

bool isPendingVerify() { return s_pending; }
bool rolledBackThisBoot() { return s_rolledBack; }
uint32_t badVersion() { return s_bad; }

void noteAttempt(uint32_t version) {
    if (s_launcher) return;  // the launcher keeps its own record
    Preferences p;
    p.begin("bootguard", false);
    p.putUInt("attempt", version);
    p.end();
}

}  // namespace boot_guard
