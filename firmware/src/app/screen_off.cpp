#include "screen_off.h"

#include <M5Cardputer.h>

#include <atomic>

#include "backlight_lab.h"
#include "brightness_log.h"
#include "events.h"
#include "screen_off_logic.h"

static_assert(screen_off::keycode::kBackspace == KEY_BACKSPACE && screen_off::keycode::kTab == KEY_TAB &&
                  screen_off::keycode::kEnter == KEY_ENTER && screen_off::keycode::kFn == KEY_FN &&
                  screen_off::keycode::kShift == KEY_LEFT_SHIFT && screen_off::keycode::kCtrl == KEY_LEFT_CTRL &&
                  screen_off::keycode::kAlt == KEY_LEFT_ALT && screen_off::keycode::kOpt == KEY_OPT,
              "key codes in screen_off_logic.h no longer match M5Cardputer");

namespace screen_off {

namespace {
Logic s_logic;
KeySet s_allowed;
uint8_t s_level = 0;  // backlight level for wake-up; only used while off
bool s_g0Free   = true;
// The backlight level actually lit (0 while off), for the device log, which
// reads it from the battery task (litLevel()).
std::atomic<uint8_t> s_lit{0};
BrightnessLog s_brightnessLog;  // one `brightness` row per settled change

void logBrightness(uint8_t level) {
    char d[8];
    snprintf(d, sizeof(d), "%u", (unsigned)level);
    events::log("brightness", d);
}

void wake() {
    M5.Display.wakeup();                // panel on, backlight at the old level
    M5.Display.setBrightness(s_level);  // then any level set while off
    backlight_lab::resume();            // an app's own PWM (ADR 0032), if it has one
    s_lit = backlight_lab::active() ? backlight_lab::litLevel() : s_level;
    char level[8];
    snprintf(level, sizeof(level), "%u", (unsigned)s_level);
    events::log("screen_on", level);  // with the backlight level it came back at
}

bool allowedOnly() {
    auto &kb          = M5Cardputer.Keyboard;
    const auto &list  = kb.keyList();
    if (list.empty() || s_allowed.empty()) return false;
    for (const auto &p : list)
        if (!s_allowed.has((uint8_t)kb.getKeyValue(p).value_first)) return false;
    return true;
}
}  // namespace

bool isOff() { return s_logic.isOff(); }

void enter() {
    if (s_logic.isOff()) return;
    uint8_t pending;
    if (s_brightnessLog.flush(pending)) logBrightness(pending);  // before screen_off
    s_level = M5.Display.getBrightness();
    // An app's own PWM or steady level goes dark too. First: it stops a
    // running hardware fade, which M5GFX's duty write would wait for.
    backlight_lab::suspend();
    M5.Display.sleep();  // backlight 0, then panel sleep-in
    s_lit = 0;
    s_logic.enter(millis(), M5Cardputer.Keyboard.keyList().size());
    events::log("screen_off");
}

void leave() {
    if (!s_logic.isOff()) return;
    s_logic.leave(millis());
    wake();
}

void leaveForMessage() {
    if (!s_logic.isOff()) return;
    s_logic.leave(millis(), false);
    wake();
}

void toggle() { isOff() ? leave() : enter(); }

bool tick() {
    auto &btn = M5.BtnA;
    Input in;
    in.now         = millis();
    in.keys        = M5Cardputer.Keyboard.keyList().size();
    in.allowedOnly = allowedOnly();
    in.g0Pressed   = btn.wasPressed();
    // Past the click decision (it comes getHoldThresh() after the release).
    in.g0Settled = !btn.isPressed() && btn.releasedFor(btn.getHoldThresh() + 50);
    Output o = s_logic.tick(in);
    if (o.wake) wake();
    // Also catches a level set before this module saw it (M5.begin at boot).
    s_lit = s_logic.isOff()          ? 0
            : backlight_lab::active() ? backlight_lab::litLevel()
                                      : M5.Display.getBrightness();
    s_g0Free = o.g0Free;
    uint8_t level;
    if (s_brightnessLog.due(in.now, level)) logBrightness(level);
    return o.keysForApp;
}

bool g0Free() { return s_g0Free; }

bool allowKey(const char *name) {
    uint8_t code;
    if (!keyCodeFor(name, code)) return false;
    s_allowed.add(code);
    return true;
}

void clearAllowedKeys() { s_allowed.clear(); }

void setBrightness(uint8_t level) {
    backlight_lab::restore();  // an app's own PWM gives the pin back to M5GFX first
    if (s_logic.isOff()) {
        s_level = level;  // the backlight is off: no change to log until screen_on
    } else {
        uint8_t from = M5.Display.getBrightness();
        if (level == from) return;
        M5.Display.setBrightness(level);
        s_lit = level;
        s_brightnessLog.changed(millis(), from, level);  // logged once it settles (tick)
    }
}

uint8_t brightness() { return s_logic.isOff() ? s_level : M5.Display.getBrightness(); }

uint8_t litLevel() { return s_lit; }

}  // namespace screen_off
