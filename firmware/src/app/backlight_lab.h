// Low-level backlight control for apps (issue #37, ADR 0032): the LEDC PWM on
// GPIO38 with any frequency, resolution, duty and phase, a hardware fade, or
// the pin held steady high or low.
//
// Normally M5GFX owns the pin (256 Hz, 9 bits, offset 16) and everything else
// sets the backlight through screen_off::setBrightness(). Once an app calls
// one of these, this module owns the pin until restore(), which hands it back
// to M5GFX at the level it had. api::cleanup() calls restore() when the app
// exits, and screen_off::setBrightness() calls it first, so the rest of the
// firmware never sees a backlight it did not set.
//
// GPIO38 also switches the LED's power (ADR 0023), which is what the app that
// uses this is for.
#pragma once

#include <stdint.h>

namespace backlight_lab {

enum class Mode : uint8_t { Default, Pwm, High, Low };

struct Info {
    Mode mode;
    uint32_t freq;    // what the LEDC timer really runs at (rounded), Hz
    uint8_t bits;
    uint32_t duty;    // what the LEDC is outputting now (moves during a fade)
    uint32_t hpoint;
    bool fading;
};

// PWM at `freq` Hz with `bits` of resolution (1..14), `duty` out of 2^bits
// (2^bits = always on), the on-time starting `hpoint` counts into each cycle.
// Returns false with `err` when the LEDC refuses (freq x 2^bits over 80 MHz,
// or a frequency its dividers can't make); the backlight is then left as it
// was. `actual` is the frequency the timer really runs at.
bool setPwm(uint32_t freq, uint8_t bits, uint32_t duty, uint32_t hpoint, uint32_t &actual,
            const char *&err);

// Hardware fade (in PWM mode) from the current duty to `target` over `ms`.
bool fade(uint32_t target, uint32_t ms, const char *&err);

// PWM off, the pin held high (full on) or low (off).
void setGpio(bool high);

Info info();
bool active();  // this module owns the pin (not Mode::Default)

// Back to M5GFX's PWM at the current level (0 while the screen is off).
void restore();

// Before M5GFX's backlight init runs again (a panel reset: Panel_Device::init
// calls light()->init()): restore(), then let go of the LEDC channel. Arduino's
// ledcAttach() refuses a pin that is still attached, and M5GFX's init has
// already switched the pin to a plain low output by then, so without this
// the backlight stays off.
void releaseForInit();

// Screen-off mode (screen_off.cpp): dark while off, the app's setting again
// on wake-up.
void suspend();
void resume();

// The level lit, 0..255, for the device log's backlight column.
uint8_t litLevel();

// Once a loop: logs a `backlight_lab` event once a change settles.
void tick();

}  // namespace backlight_lab
