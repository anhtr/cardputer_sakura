// When to log a setting that can change many times a second (a slider held
// down), with no hardware calls, so the host tests (tests/test_settle_log.py)
// can run it. Same rules as `brightness` (ADR 0028), for any setting the
// caller can describe as a short text (ADR 0032):
//
//   - Tell it about each change with changed(). Once nothing has changed for
//     kSettleMs, due() says to log the setting as it is then: one row for a
//     held slider, not one per step.
//   - A setting that keeps changing is still logged every kMaxHoldMs.
//   - Nothing is logged when the text is the same as the last row (back where
//     it started), so a run that ends at the old value gives no row.
//   - flush() logs a pending change at once (before a reset row, say).
#pragma once

#include <stdint.h>
#include <string.h>

namespace settle_log {

constexpr uint32_t kSettleMs  = 1000;
constexpr uint32_t kMaxHoldMs = 10000;
constexpr size_t kTextMax     = 40;  // the event log's detail column (events.cpp)

class SettleLog {
public:
    // What the setting is when nothing has been logged yet (the default), so
    // coming back to it is not logged.
    void baseline(const char *text) {
        copy(text);
        pending_ = false;
    }

    // The setting changed at `now`.
    void changed(uint32_t now) {
        if (!pending_) {
            pending_ = true;
            first_   = now;
        }
        last_ = now;
    }

    // Once a loop, with the setting as it is now. True when a row with
    // `current` should be written now.
    bool due(uint32_t now, const char *current) {
        if (!pending_) return false;
        if (now - last_ < kSettleMs && now - first_ < kMaxHoldMs) return false;
        return take(current);
    }

    // True if a pending change should be logged now, with `current`.
    bool flush(const char *current) { return pending_ && take(current); }

    bool pending() const { return pending_; }

private:
    bool take(const char *current) {
        pending_ = false;
        if (strncmp(current, logged_, kTextMax - 1) == 0) return false;
        copy(current);
        return true;
    }

    void copy(const char *text) {
        strncpy(logged_, text, kTextMax - 1);
        logged_[kTextMax - 1] = 0;
    }

    bool pending_ = false;
    uint32_t first_ = 0;
    uint32_t last_  = 0;
    char logged_[kTextMax] = "";
};

}  // namespace settle_log
