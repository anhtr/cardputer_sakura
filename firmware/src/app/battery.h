// Battery monitor: a background task that reads the battery voltage about
// every 10 ms, all the time (in the launcher, in apps, during updates), and
// keeps the battery state (see battery_detect.h). The same task drives the
// device log (device_log.h: sampled every 10 ms, one row a minute, with this
// minute's battery readings) and writes the event log's queue (events.h).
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

// Writes the device log's row for the minute so far, and any queued events,
// now instead of at the end of the minute, and waits until both are on the
// card. False if a write failed (no card, a card error) or the task did not
// answer within timeoutMs. For the low-battery power-off: when it returns
// true nothing is lost and no SD card write is in progress.
bool writeNow(uint32_t timeoutMs);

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

}  // namespace battery
