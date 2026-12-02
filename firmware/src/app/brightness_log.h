// When to log a `brightness` event (ADR 0028), with no hardware calls, so the
// host tests (tests/test_brightness_log.py) can run it. screen_off.cpp tells
// it about each backlight change and asks once a loop whether to log.
//
//   - A change is logged once the level has stayed put for kSettleMs, so a
//     slider held down (the LED app) gives one row, not one per step.
//   - A level that keeps changing (an app animating the backlight) is still
//     logged every kMaxHoldMs, so the log can't fall far behind.
//   - If the level ends where the run of changes started, nothing is logged.
//   - flush() logs a pending level at once, before the screen turns off, so
//     `brightness` stays ahead of `screen_off` in the log.
#pragma once

#include <stdint.h>

namespace screen_off {

constexpr uint32_t kSettleMs  = 1000;
constexpr uint32_t kMaxHoldMs = 10000;

class BrightnessLog {
public:
    // The backlight went from `from` to `to` at `now` (screen on).
    void changed(uint32_t now, uint8_t from, uint8_t to) {
        if (!pending_) {
            pending_ = true;
            from_    = from;
            first_   = now;
        }
        level_ = to;
        last_  = now;
    }

    // Once a loop. True when a row should be written now, with `level`.
    bool due(uint32_t now, uint8_t &level) {
        if (!pending_) return false;
        if (now - last_ < kSettleMs && now - first_ < kMaxHoldMs) return false;
        return take(level);
    }

    // Before the screen turns off: true if a pending level should be logged.
    bool flush(uint8_t &level) { return pending_ && take(level); }

private:
    bool take(uint8_t &level) {
        bool moved = level_ != from_;
        level      = level_;
        pending_   = false;  // the next change starts a new run from the level lit then
        return moved;
    }

    bool pending_  = false;
    uint8_t from_  = 0;
    uint8_t level_ = 0;
    uint32_t first_ = 0;
    uint32_t last_  = 0;
};

}  // namespace screen_off
