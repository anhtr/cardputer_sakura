// The four times a bit to the RGB LED is made of (ADR 0043), with no hardware calls, so
// the host tests (tests/test_led_timing.py) can run it. A bit starts high and ends low;
// how long it stays high tells the LED whether it is a 0 or a 1.
#pragma once

#include <stdint.h>

namespace led_lab {

constexpr uint32_t kTickHz = 40000000;           // the RMT's clock for the LED
constexpr long kStepNs     = 1000000000 / kTickHz;  // 25 ns
// Far wider than any WS2812 takes, and far below the 280 us of low that end a color.
constexpr long kMinNs = 50, kMaxNs = 5000;

struct Timing {
    uint16_t ns[4];  // 0 high, 0 low, 1 high, 1 low
    bool operator==(const Timing &o) const {
        for (int i = 0; i < 4; i++)
            if (ns[i] != o.ns[i]) return false;
        return true;
    }
};

constexpr Timing kDefaultTiming = {{300, 900, 900, 300}};  // M5Unified's own

// `ns` rounded to what the clock can make. False if one is out of range.
inline bool roundTiming(const long ns[4], Timing &out) {
    Timing t;
    for (int i = 0; i < 4; i++) {
        if (ns[i] < kMinNs || ns[i] > kMaxNs) return false;
        t.ns[i] = (uint16_t)((ns[i] + kStepNs / 2) / kStepNs * kStepNs);
    }
    out = t;
    return true;
}

}  // namespace led_lab
