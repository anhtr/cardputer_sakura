// Orbit data over Wi-Fi for the GPS receiver (ADR 0040). An option, off by
// default. While it is on:
//
//   - Before an app that uses the receiver opens, the home screen downloads
//     where the GPS satellites are (NOAA's public hourly file, gps_orbits.h) and
//     keeps it on the SD card, outside the folder that file sync uploads.
//   - gps_lab gives it to the receiver with the time and a rough place, so it can
//     find weaker signals and needs less time.
//   - The place is the last real fix, rounded to a tenth of a degree (about 10
//     km), in this device's flash only. Nothing sends it anywhere.
//
// Switching it off erases both. The receiver itself keeps nothing for good: the
// data goes stale within hours, and is gone without power.
#pragma once

#include <Arduino.h>

#include "gps_orbits.h"

namespace gps_assist {

void begin();  // from app_setup()

bool on();
bool setOn(bool on, const char *&err);

// The app that uses the receiver, so that the next time it opens the download
// comes first.
void usedBy(const String &folder);

// The home screen, before it starts an app and while Wi-Fi may be on: downloads
// if it is this app, the option is on and the copy on the card is an hour old.
// Shows a screen; Fn+Esc skips.
void beforeApp(const String &folder);

// A real fix, in tenths of a degree. Saved if the option is on and it changed.
void notePlace(int lat10, int lon10);

// What to give the receiver now. `records` gets up to gps_orbits::kSats times
// kRecord bytes. Returns how many; 0 with the reason in `why`.
int load(uint8_t *records, const char *&why);
// The message that goes first: the time now, and the place if there is one.
// False without a clock.
bool aid(uint8_t out[gps_orbits::kAid]);

struct Info {
    bool on, place;
    int satellites;  // on the card, fresh enough to use
    int ageMin;      // since the download; -1: none
};
Info info();

}  // namespace gps_assist
