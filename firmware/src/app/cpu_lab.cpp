#include "cpu_lab.h"

#include <Arduino.h>
#include <esp_sleep.h>
#include <esp_timer.h>

#include "../system/wifi_setup.h"
#include "events.h"
#include "settle_log.h"

namespace cpu_lab {

namespace {

constexpr uint32_t kWifiMinMhz  = 80;    // Wi-Fi needs the PLL clock
constexpr uint32_t kSleepIdleMs = 1000;  // no light sleep this long: "sleep off"

bool s_started       = false;  // the log has its baseline
uint32_t s_sleepMs   = 0;      // the app's last light sleep, 0 = not sleeping
uint32_t s_lastSleep = 0;      // millis() after it
settle_log::SettleLog s_log;

void describe(char *d, size_t n) {
    if (s_sleepMs) {
        snprintf(d, n, "%lu MHz sleep %lu ms", (unsigned long)freqMhz(), (unsigned long)s_sleepMs);
    } else {
        snprintf(d, n, "%lu MHz sleep off", (unsigned long)freqMhz());
    }
}

// Call before the change, so the baseline is the state the app found.
void beforeChange() {
    if (s_started) return;
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    s_log.baseline(d);
    s_started = true;
}

}  // namespace

bool setFreq(uint32_t mhz, const char *&err) {
    if (mhz < kWifiMinMhz && wifi_setup::isOn()) {
        err = "wi-fi is on";
        return false;
    }
    if (mhz == freqMhz()) return true;
    beforeChange();
    if (!setCpuFrequencyMhz(mhz)) {
        err = "not supported";
        return false;
    }
    s_log.changed(millis());
    return true;
}

uint32_t freqMhz() { return getCpuFrequencyMhz(); }
uint32_t apbHz() { return getApbFrequency(); }
uint32_t xtalMhz() { return getXtalFrequencyMhz(); }
const char *supported() { return getSupportedCpuFrequencyMhz(); }

bool lightSleep(uint32_t ms, uint32_t &sleptUs, const char *&err) {
    if (wifi_setup::isOn()) {
        err = "wi-fi is on";
        return false;
    }
    if (ms < 1) ms = 1;
    if (ms > kMaxSleepMs) ms = kMaxSleepMs;
    if (ms != s_sleepMs) {
        beforeChange();
        s_sleepMs = ms;
        s_log.changed(millis());
    }
    int64_t t0 = esp_timer_get_time();
    esp_sleep_enable_timer_wakeup((uint64_t)ms * 1000);
    esp_err_t rc = esp_light_sleep_start();
    esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_TIMER);
    sleptUs     = (uint32_t)(esp_timer_get_time() - t0);
    s_lastSleep = millis();
    if (rc != ESP_OK) {
        err = esp_err_to_name(rc);
        return false;
    }
    return true;
}

void restore() {
    bool changed = s_sleepMs != 0;
    s_sleepMs    = 0;
    if (freqMhz() != kDefaultMhz) {
        setCpuFrequencyMhz(kDefaultMhz);
        changed = true;
    }
    if (changed) s_log.changed(millis());
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.flush(d)) events::log("cpu", d);
    s_started = false;  // the next app starts from a fresh baseline
}

void tick() {
    uint32_t now = millis();
    if (s_sleepMs && now - s_lastSleep > kSleepIdleMs) {  // the app stopped sleeping
        s_sleepMs = 0;
        s_log.changed(now);
    }
    if (!s_log.pending()) return;
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.due(now, d)) events::log("cpu", d);
}

}  // namespace cpu_lab
