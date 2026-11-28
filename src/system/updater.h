// Checks GitHub Releases, installs newer firmware, and syncs SD apps. PROTECTED: see CLAUDE.md.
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
bool tick();

// Check right now. With interactive = true, asks before installing and shows
// the result on screen. Does not return if an update is installed.
Result checkNow(bool interactive);

// Reinstall the newest release even if it is not newer (recovery).
Result reinstallLatest();

// Re-download the app bundle onto the SD card right now. Shows the result.
bool syncAppsNow();

}  // namespace updater
