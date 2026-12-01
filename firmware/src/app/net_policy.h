// When Wi-Fi is on, decided by the home screen (ADR 0017). Turning the radio
// on and off is wifi_setup's job (src/system/wifi_setup.h); this file only
// decides when.
//
//   - Every boot starts connecting in the background (main.cpp), whatever the
//     setting, so the clock gets set.
//   - Each app declares what it needs ("-- network: wifi|https", or nothing).
//     An app that needs nothing runs with Wi-Fi off, for the RAM; one that
//     needs it gets "Connecting to Wi-Fi..." first if it was not connected.
//   - Setting "Wi-Fi: always on" (default): the home screen keeps it on.
//     "Wi-Fi: only when needed": the home screen turns it off once the clock
//     is set (or 30 s after connecting, or 15 s without connecting) and no
//     update check or file sync is waiting for it. Update checks and
//     automatic file sync turn it back on themselves (updater::tick,
//     file_sync::tick), and it goes off again after.
#pragma once
#include "../runtime/memory_policy.h"

namespace net_policy {

void begin();  // from app_setup()

// From app_loop(). Turns Wi-Fi off when the setting says so. Returns true
// when the Wi-Fi state changed (so the title bar icon can be redrawn).
bool tick();

// "Only when needed" (true) or "always on" (false). Saved in flash.
bool onDemand();
void setOnDemand(bool on);

// Before starting an app: Wi-Fi off for an app that needs none, on (with a
// "Connecting" screen, Fn+` skips) for one that does. If connecting fails the
// app starts anyway; net.connected() is then false.
void beforeApp(memory_policy::Network need);

// After the app closed: back to what the home screen wants.
void afterApp();

enum class State { Off, Connecting, Connected };
State state();

}  // namespace net_policy
