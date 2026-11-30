// Checks GitHub Releases, hands newer firmware to the launcher, and syncs SD apps.
// PROTECTED: see CLAUDE.md.
#pragma once
#include <stdint.h>

namespace updater {

enum class Result {
    UpToDate,
    Postponed,     // user pressed a key during the countdown, or said no
    SkippedBad,    // newest release is the one that just failed and rolled back
    NoRepo,        // built without a GitHub repo (local build without a remote)
    NoWifi,
    Failed,        // network or flash error
};

// Background check, called from loop(). Runs every cfg::kUpdateCheckIntervalMs
// and installs automatically after a short on-screen countdown.
// Returns true if it drew on the screen (so the app should redraw).
// When a check is due and Wi-Fi is not connected, it turns Wi-Fi on if it was
// off and waits for it quietly over the next ticks (cfg::kUpdateWifiWaitMs),
// then tries again later (cfg::kUpdateRetryMs). It never turns Wi-Fi off:
// the home screen does that (app/net_policy.h).
bool tick();

// True while a background check is due or waiting for Wi-Fi, so Wi-Fi
// should stay on for it.
bool wantsWifi();

// Check right now. With interactive = true, asks before installing and shows
// the result on screen. Does not return if an update is installed.
Result checkNow(bool interactive);

// Re-download the app bundle onto the SD card right now. Shows the result.
bool syncAppsNow();

}  // namespace updater
