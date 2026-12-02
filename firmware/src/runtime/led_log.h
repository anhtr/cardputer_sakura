// When to log `led_on` / `led_off` (ADR 0030), with no hardware calls, so the
// host tests (tests/test_led_log.py) can run it. api.cpp tells it what the app
// asked for on each led.* call and asks once a loop (api::tick) whether to log.
//
//   - `led_on` is logged at once, when the LED goes from dark to lit.
//   - `led_off` is logged only once the LED has stayed dark for kSettleMs.
//     A pattern that goes dark for a moment (blink, breathe) stays one
//     `led_on` row instead of two rows each time it flashes.
//   - flush() logs a pending or current `led_off` at once, when the app exits.
//
// `led_off` is written kSettleMs after the LED went dark; its time is when
// it was written.
#pragma once

#include <stdint.h>

namespace api {

class LedLog {
public:
    static constexpr uint32_t kSettleMs = 1000;

    // What the app asked for at `now`: lit (a color above 0 and brightness
    // above 0) or dark. True when `led_on` should be logged now.
    bool changed(uint32_t now, bool lit) {
        if (lit) {
            darkPending_ = false;
            if (logged_) return false;
            logged_ = true;
            return true;
        }
        if (logged_ && !darkPending_) {
            darkPending_ = true;
            darkSince_   = now;
        }
        return false;
    }

    // Once a loop. True when `led_off` should be logged now.
    bool due(uint32_t now) {
        if (!darkPending_ || now - darkSince_ < kSettleMs) return false;
        darkPending_ = false;
        logged_      = false;
        return true;
    }

    // The app exits and the LED is turned off: true if `led_off` should be
    // logged (the log last said `led_on`). Starts afresh for the next app.
    bool flush() {
        bool was     = logged_;
        logged_      = false;
        darkPending_ = false;
        return was;
    }

private:
    bool logged_      = false;  // the log last said `led_on`
    bool darkPending_ = false;  // dark since darkSince_, not logged yet
    uint32_t darkSince_ = 0;
};

}  // namespace api
