// Screen on/off (issue #5: a single click on G0 toggles it).
//
// "Off" puts the panel to sleep and turns the backlight off. Nothing else
// changes: the app keeps running, keys still reach it, and drawing still goes
// to the panel's memory, so turning the screen back on shows the latest frame.
//
// While the screen is off, set the backlight level through setBrightness()
// here, not M5.Display.setBrightness(): the level is remembered and applied
// when the screen comes back on, instead of lighting the backlight.
#pragma once

#include <stdint.h>

namespace screen_power {

bool isOn();
void toggle();
void on();
void off();

// Backlight level 0..255. Applied now if the screen is on, else on wake-up.
void setBrightness(uint8_t level);
uint8_t brightness();

}  // namespace screen_power
