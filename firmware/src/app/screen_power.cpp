#include "screen_power.h"

#include <M5Cardputer.h>

namespace screen_power {

namespace {
bool s_off      = false;
uint8_t s_level = 0;  // backlight level to restore; only used while off
}  // namespace

bool isOn() { return !s_off; }

void off() {
    if (s_off) return;
    s_level = M5.Display.getBrightness();
    M5.Display.sleep();  // backlight 0, then panel sleep-in
    s_off = true;
}

void on() {
    if (!s_off) return;
    M5.Display.wakeup();                // panel on, backlight at the old level
    M5.Display.setBrightness(s_level);  // then any level set while off
    s_off = false;
}

void toggle() { s_off ? on() : off(); }

void setBrightness(uint8_t level) {
    if (s_off)
        s_level = level;
    else
        M5.Display.setBrightness(level);
}

uint8_t brightness() { return s_off ? s_level : M5.Display.getBrightness(); }

}  // namespace screen_power
