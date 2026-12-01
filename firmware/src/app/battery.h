// Battery monitor: a background task that reads the battery voltage about
// every 10 ms, all the time (in the launcher, in apps, during updates), keeps
// the battery state (see battery_detect.h), and, when turned on, logs one row
// a minute to the SD card: one file per boot,
// /files_sakura/logs/battery/log_fwbattery_<boot>[-<UTC date>].csv
// (see sakura_files.h). Each row also has the internal heap: free now,
// lowest this minute (sampled every 10 ms), lowest since boot and largest
// free block (issue #12).
//
// This task is the only code that reads the battery ADC. Everything else
// (the launcher icon, sys.battery(), sys.battery_mv()) uses its results, so
// two tasks never use the ADC at once.
#pragma once
#include <Arduino.h>

#include "battery_detect.h"

namespace battery {

// Starts the task. Safe to call again.
void begin();
bool running();

struct State {
    float mv;          // smoothed voltage, 0 = no reading yet
    int percent;       // from a typical LiPo curve (a guide only)
    Phase phase;
    bool charging;
    bool noBatt;       // battery switched off, running on USB
    float drainPctH;   // % of a full battery per hour, -1 = not known yet
    int drainLevel;    // 1 low, 2 medium, 3 high, 0 = not known yet
    uint32_t version;  // changes whenever anything shown changes
};
State state();

// The newest single reading, exactly as read (may be 0 or nonsense if the
// battery is switched off). For sys.battery() and sys.battery_mv().
int lastRawMv();

// Logging to the SD card (above). Saved across restarts; off by default.
bool logging();
void setLogging(bool on);

// What the device is doing, for the log ("launcher", "app:snake", ...), and
// the running app's version ("" when no app runs).
void setActivity(const char *what, const char *appVersion = "");

}  // namespace battery
