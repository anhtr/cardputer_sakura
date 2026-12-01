#include "screen_off.h"

#include <M5Cardputer.h>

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

void wake() {
    M5.Display.wakeup();                // panel on, backlight at the old level
    M5.Display.setBrightness(s_level);  // then any level set while off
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
    s_level = M5.Display.getBrightness();
    M5.Display.sleep();  // backlight 0, then panel sleep-in
    s_logic.enter(millis(), M5Cardputer.Keyboard.keyList().size());
    events::log("screen_off");
}

void leave() {
    if (!s_logic.isOff()) return;
    s_logic.leave(millis());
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
    s_g0Free = o.g0Free;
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
    if (s_logic.isOff()) {
        s_level = level;  // the backlight is off: no change to log until screen_on
    } else if (level != M5.Display.getBrightness()) {
        M5.Display.setBrightness(level);
        char d[8];
        snprintf(d, sizeof(d), "%u", (unsigned)level);
        events::log("brightness", d);
    }
}

uint8_t brightness() { return s_logic.isOff() ? s_level : M5.Display.getBrightness(); }

}  // namespace screen_off
