// The RGB LED's data line for apps (ADR 0043): M5Unified's own LED code over a bus that
// this module keeps hold of, so that the length of its bits can be changed.
#pragma once

#include "led_timing.h"

namespace led_lab {

// Gives M5.Led our bus. Before the first M5.Led call since boot: M5Unified sets up its
// own only at that call, and ours then takes its place. Later calls only open a bus that
// could not be opened again before.
void begin();

// New bit times in ns (0 high, 0 low, 1 high, 1 low), from the next color sent. False
// with `err` if one is out of range or the hardware refuses; the old ones are then kept.
bool setTiming(const long ns[4], const char *&err);

const Timing &timing();  // in use now

// Back to the usual times. api::cleanup() calls this before it turns the LED off.
void restore();

}  // namespace led_lab
