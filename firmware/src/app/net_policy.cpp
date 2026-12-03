#include "net_policy.h"

#include <M5Cardputer.h>
#include <Preferences.h>

#include "../system/boot_guard.h"
#include "../system/ui.h"
#include "../system/updater.h"
#include "../system/wifi_setup.h"
#include "clock_sync.h"
#include "file_sync.h"

namespace net_policy {

namespace {

constexpr const char *kPrefs = "net";
constexpr const char *kKey   = "ondemand";

// "Only when needed": how long the home screen keeps Wi-Fi on for the clock
// before it has been set this boot (issue #10, "Time sync at boot").
constexpr uint32_t kClockAfterConnectMs = 30000;  // connected, NTP not answering
constexpr uint32_t kClockConnectMs      = 15000;  // saved network not in range
// How long an app that needs the network waits for it before starting anyway.
constexpr uint32_t kAppConnectMs = 12000;

bool s_onDemand          = false;
State s_last             = State::Off;
uint32_t s_onSince       = 0;  // when it last went from off (or dropped) to connecting
uint32_t s_connectedSince = 0;
uint32_t s_syncsAtConnect = 0;  // clock_sync::syncCount() when this connection came up

// Notes state changes. Returns true if the state changed since last time.
bool observe() {
    State st = state();
    if (st == s_last) return false;
    uint32_t now = millis();
    if (st == State::Connecting) s_onSince = now;
    if (st == State::Connected) {
        if (s_last == State::Off) s_onSince = now;
        s_connectedSince = now;
        s_syncsAtConnect = clock_sync::syncCount();
        // SNTP polls hourly; ask it to sync now that Wi-Fi is back.
        if (clock_sync::syncedThisBoot()) clock_sync::resync();
    }
    s_last = st;
    return true;
}

// Keep Wi-Fi on a while for the clock: on every connection until SNTP has
// answered on it (or kClockAfterConnectMs), and before the first sync of
// this boot also while connecting (up to kClockConnectMs).
bool holdForClock() {
    uint32_t now = millis();
    switch (s_last) {
        case State::Connected:
            return clock_sync::syncCount() == s_syncsAtConnect &&
                   now - s_connectedSince < kClockAfterConnectMs;
        case State::Connecting:
            return !clock_sync::syncedThisBoot() && now - s_onSince < kClockConnectMs;
        default: return false;
    }
}

bool cancelConnect() {
    boot_guard::tick();
    return ui::pollKey() && ui::isEscape(M5Cardputer.Keyboard.keysState());
}

}  // namespace

void begin() {
    Preferences p;
    p.begin(kPrefs, true);
    s_onDemand = p.getBool(kKey, false);
    p.end();
    s_last = State::Off;
    observe();
}

State state() {
    if (wifi_setup::isConnected()) return State::Connected;
    return wifi_setup::isOn() ? State::Connecting : State::Off;
}

bool tick() {
    bool changed = observe();
    if (s_onDemand && s_last != State::Off && !updater::wantsWifi() && !file_sync::wantsWifi() &&
        !holdForClock()) {
        wifi_setup::off();
        observe();
        changed = true;
    }
    return changed;
}

bool onDemand() { return s_onDemand; }

void setOnDemand(bool on) {
    s_onDemand = on;
    Preferences p;
    p.begin(kPrefs, false);
    p.putBool(kKey, on);
    p.end();
    if (!on) wifi_setup::start();  // always on: connect again in the background
}

void beforeApp(memory_policy::Network need) {
    if (need == memory_policy::Network::None) {
        wifi_setup::off();  // its memory goes to the app
    } else if (!wifi_setup::isConnected() && wifi_setup::hasSaved()) {
        ui::screen("Wi-Fi");
        ui::line(0, "Connecting to Wi-Fi...");
        ui::footer("Fn+Esc skip");
        if (!wifi_setup::on(kAppConnectMs, cancelConnect)) {
            ui::line(1, "Not connected; starting anyway", TFT_YELLOW);
            delay(1000);
        }
    }
    observe();
}

void afterApp() {
    if (!s_onDemand) wifi_setup::start();  // no-op if it is still on
    observe();
}

}  // namespace net_policy
