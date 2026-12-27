#include "led_lab.h"

#include <M5Unified.h>
#include <utility/led/LED_Strip_Class.hpp>

#include <memory>

namespace led_lab {

namespace {

constexpr int kPin = 21;  // the WS2812's data line

std::shared_ptr<m5::LedBus_RMT> s_bus;
Timing s_timing = kDefaultTiming;
bool s_broken   = false;  // the bus could not be opened again: nothing reaches the LED

void configure(const Timing &t) {
    auto cfg      = s_bus->getConfig();
    cfg.pin_data  = kPin;
    cfg.frequency = kTickHz;
    cfg.t0h_ns    = t.ns[0];
    cfg.t0l_ns    = t.ns[1];
    cfg.t1h_ns    = t.ns[2];
    cfg.t1l_ns    = t.ns[3];
    s_bus->setConfig(cfg);
}

// The times are fixed when the bus is set up, so it is closed and opened again. The
// LED keeps its color meanwhile: the line only goes low.
bool reopen(const Timing &t) {
    delay(1);  // a color takes 0.03 ms and its end 0.28: let the last one out
    s_bus->release();
    configure(t);
    s_broken = !s_bus->init();
    if (!s_broken) s_timing = t;
    return !s_broken;
}

}  // namespace

void begin() {
    if (s_bus) {
        if (s_broken) reopen(kDefaultTiming);  // an earlier app left it shut: try again
        return;
    }
    s_bus = std::make_shared<m5::LedBus_RMT>();
    configure(s_timing);
    auto strip = std::make_shared<m5::LED_Strip_Class>();  // one LED, green first
    strip->setBus(s_bus);
    M5.Led.setLedInstance(strip);
}

bool setTiming(const long ns[4], const char *&err) {
    Timing t;
    if (!roundTiming(ns, t)) {
        err = "out of range";
        return false;
    }
    begin();
    if (t == s_timing && !s_broken) return true;
    const Timing before = s_timing;
    if (reopen(t)) return true;
    reopen(before);
    err = "LED bus error";
    return false;
}

const Timing &timing() { return s_timing; }

void restore() {
    if (!s_bus || (s_timing == kDefaultTiming && !s_broken)) return;
    if (!reopen(kDefaultTiming)) reopen(kDefaultTiming);  // begin() tries again for the next app
}

}  // namespace led_lab
