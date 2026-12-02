// When the battery is too low to keep running (ADR 0026). Plain C++ with no
// Arduino calls, so tests/test_low_battery.py runs it on a computer; the
// screens and the power-off are in low_battery.cpp.
//
// Lithium cells wear out when they are run below about 3.0 V, and the
// firmware used to run until the voltage was too low for the chip (2.9 V,
// boot 10 of the first synced logs). From that run (home screen, Wi-Fi off):
//   3.35 V: about 1 h 50 min before the brownout   -> warn
//   3.30 V: about 1 h 10 min before the brownout   -> power off
// So powering off at 3.30 V gives up about an hour of a ~22 hour charge and
// leaves the cell well clear of 3.0 V, including the slow drain while off.
//
// Each line must be crossed for a whole minute, by the smoothed voltage, so a
// short sag (Wi-Fi sending, an app's burst) never turns the device off.
// Nothing happens while charging or with the battery switched off (running
// on USB): then the voltage does not say how full the battery is.
#pragma once
#include <stdint.h>

namespace low_battery {

constexpr int kWarnMv        = 3350;
constexpr int kOffMv         = 3300;
constexpr int kHysteresisMv  = 30;     // back above line + this: the line is cleared
constexpr uint32_t kHoldMs   = 60000;  // below a line this long before acting

enum class Level { Ok, Warn, Off };

struct Logic {
    Level level          = Level::Ok;
    uint32_t warnSince   = 0;  // when it went below kWarnMv (0 = not below)
    uint32_t offSince    = 0;

    // now: ms; mv: smoothed battery voltage (0 = no reading yet).
    Level update(uint32_t now, float mv, bool charging, bool noBattery) {
        if (mv <= 0 || charging || noBattery) {
            warnSince = offSince = 0;
            return level = Level::Ok;
        }
        track(warnSince, now, mv, kWarnMv);
        track(offSince, now, mv, kOffMv);
        bool off  = offSince && now - offSince >= kHoldMs;
        bool warn = warnSince && now - warnSince >= kHoldMs;
        // Once warned, stay warned until the voltage is clearly back up.
        if (off) level = Level::Off;
        else if (warn || (level != Level::Ok && warnSince)) level = Level::Warn;
        else level = Level::Ok;
        return level;
    }

   private:
    static void track(uint32_t &since, uint32_t now, float mv, int line) {
        if (mv <= line) {
            if (!since) since = now ? now : 1;
        } else if (mv > line + kHysteresisMv) {
            since = 0;
        }
    }
};

}  // namespace low_battery
