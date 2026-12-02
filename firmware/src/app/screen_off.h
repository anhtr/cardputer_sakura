// Screen-off mode (issue #5). A feature on its own: G0 is one way to turn it
// on (g0_button.cpp), and any code may call it.
//
// Off = panel asleep and backlight off. The app keeps running and drawing
// still reaches the panel's memory, so the latest frame shows on wake-up.
// While off, keys don't reach the app or the home screen; a key or G0 wakes
// the screen after a 1 s embargo, and that press, and any in the first second
// after waking, is swallowed. The rules are
// in screen_off_logic.h.
//
// Set the backlight through setBrightness() here, not M5.Display directly:
// while off, the level is kept for wake-up instead of lighting a sleeping
// panel.
#pragma once

#include <stdint.h>

namespace screen_off {

bool isOff();
void enter();   // screen off
void leave();   // screen on
// Screen on for a system message (low battery): the first key press counts,
// with no 1 s wait, since no key press woke it.
void leaveForMessage();
void toggle();

// Once per loop, after M5Cardputer.update() (sys_input.cpp). Returns whether
// the app / home screen may read the keyboard this loop; g0Free() says
// whether G0 bindings may run.
bool tick();
bool g0Free();

// Keys that, while the screen is off, go to the app and don't wake it. Names
// as in keys.down(). allowKey() returns false for an unknown name.
// clearAllowedKeys() when the app exits.
bool allowKey(const char *name);
void clearAllowedKeys();

// Backlight level 0..255. Applied now if the screen is on, else on wake-up.
// Ends an app's low-level backlight control (backlight_lab.h) first.
void setBrightness(uint8_t level);
uint8_t brightness();

// The level the backlight is lit at right now: 0 while the screen is off.
// Safe to call from any task (the device log reads it every 10 ms).
uint8_t litLevel();

}  // namespace screen_off
