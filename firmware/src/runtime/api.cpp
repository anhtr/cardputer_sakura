// Lua app API. The full reference for app authors is docs/APP_API.md: keep the
// two in sync. To add an ability, write a `static int l_xxx(lua_State *L)`
// function and add it to one of the tables in registerAll().
#include "api.h"

#include <HTTPClient.h>
#include <M5Cardputer.h>
#include <NetworkClientSecure.h>
#include <WiFi.h>
#include <esp_heap_caps.h>
#include <esp_random.h>
#include <esp_timer.h>

#include "../app/app_keys.h"
#include "../app/backlight_lab.h"
#include "../app/battery.h"
#include "../app/cpu_lab.h"
#include "../app/crypto_core.h"
#include "../app/espnow_lab.h"
#include "../app/events.h"
#include "../app/gps_assist.h"
#include "../app/gps_lab.h"
#include "../app/gps_logic.h"
#include "../app/imu_lab.h"
#include "../app/imu_logic.h"
#include "../app/led_lab.h"
#include "../app/lora_lab.h"
#include "../app/lora_logic.h"
#include "../app/mic_lab.h"
#include "../app/mic_logic.h"
#include "../app/panel_lab.h"
#include "../app/sakura_files.h"
#include "../app/screen_off.h"
#include "../app/screen_off_logic.h"
#include "../app/sys_input.h"
#include "../app/wifi_lab.h"
#include "../system/app_sync.h"
#include "../system/boot_guard.h"
#include "../system/config.h"
#include "../system/storage.h"
#include "../system/wifi_setup.h"
#include "led_log.h"
#include "lua_host.h"

extern "C" {
#include "lauxlib.h"
#include "lua.h"
}

namespace api {

namespace {

// ---------------------------------------------------------------- screen ---

M5Canvas *s_canvas = nullptr;  // set while the app uses screen.buffered(true)
bool s_direct = false;          // screen.direct(true): draw on the screen, keep the buffer
bool s_overdrawn = false;       // the firmware drew over the app's screen and couldn't put it back
uint8_t s_brightness = 128;     // restored when the app exits
bool s_ledUsed = false;         // this app touched the LED (see the led section)

lgfx::LGFXBase &target() {
    if (s_canvas && !s_direct) return *s_canvas;
    return M5Cardputer.Display;
}

uint16_t colorArg(lua_State *L, int idx, uint16_t def) {
    return (uint16_t)luaL_optinteger(L, idx, def);
}

int l_clear(lua_State *L) {
    target().fillScreen(colorArg(L, 1, TFT_BLACK));
    return 0;
}

// App text is Font0 read as code page 437: each byte of the string is one of
// its 256 glyphs, so "\24" is an up arrow and "\248" a degree sign. M5GFX
// decodes UTF-8 by default, which drops every byte below 0x20 and every byte
// above 0x7F (Font0 has no glyphs past 255), so those glyphs never showed.
// The switches are put back after each call; the home screen expects defaults.
struct Cp437Text {
    lgfx::LGFXBase &t;
    explicit Cp437Text(lgfx::LGFXBase &gfx, int scale) : t(gfx) {
        t.setFont(&fonts::Font0);
        t.setTextSize(constrain(scale, 1, 6));
        t.setAttribute(lgfx::utf8_switch, false);
        t.setAttribute(lgfx::cp437_switch, true);
    }
    ~Cp437Text() {
        t.setAttribute(lgfx::utf8_switch, true);
        t.setAttribute(lgfx::cp437_switch, false);
    }
};

int l_text(lua_State *L) {
    int x            = luaL_checkinteger(L, 1);
    int y            = luaL_checkinteger(L, 2);
    const char *str  = luaL_checkstring(L, 3);
    uint16_t color   = colorArg(L, 4, TFT_WHITE);
    int scale        = luaL_optinteger(L, 5, 2);
    Cp437Text text(target(), scale);
    text.t.setTextDatum(top_left);
    text.t.setTextColor(color);  // transparent background
    text.t.drawString(str, x, y);
    return 0;
}

int l_textWidth(lua_State *L) {
    const char *str = luaL_checkstring(L, 1);
    int scale       = luaL_optinteger(L, 2, 2);
    Cp437Text text(target(), scale);
    lua_pushinteger(L, text.t.textWidth(str));
    return 1;
}

int l_rect(lua_State *L) {
    int x = luaL_checkinteger(L, 1), y = luaL_checkinteger(L, 2);
    int w = luaL_checkinteger(L, 3), h = luaL_checkinteger(L, 4);
    uint16_t c = colorArg(L, 5, TFT_WHITE);
    if (lua_toboolean(L, 6)) target().fillRect(x, y, w, h, c);
    else target().drawRect(x, y, w, h, c);
    return 0;
}

int l_circle(lua_State *L) {
    int x = luaL_checkinteger(L, 1), y = luaL_checkinteger(L, 2), r = luaL_checkinteger(L, 3);
    uint16_t c = colorArg(L, 4, TFT_WHITE);
    if (lua_toboolean(L, 5)) target().fillCircle(x, y, r, c);
    else target().drawCircle(x, y, r, c);
    return 0;
}

int l_line(lua_State *L) {
    target().drawLine(luaL_checkinteger(L, 1), luaL_checkinteger(L, 2), luaL_checkinteger(L, 3),
                      luaL_checkinteger(L, 4), colorArg(L, 5, TFT_WHITE));
    return 0;
}

int l_pixel(lua_State *L) {
    target().drawPixel(luaL_checkinteger(L, 1), luaL_checkinteger(L, 2), colorArg(L, 3, TFT_WHITE));
    return 0;
}

int l_rgb(lua_State *L) {
    int r = constrain((int)luaL_checkinteger(L, 1), 0, 255);
    int g = constrain((int)luaL_checkinteger(L, 2), 0, 255);
    int b = constrain((int)luaL_checkinteger(L, 3), 0, 255);
    lua_pushinteger(L, ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3));
    return 1;
}

int l_width(lua_State *L) {
    lua_pushinteger(L, M5Cardputer.Display.width());
    return 1;
}

int l_height(lua_State *L) {
    lua_pushinteger(L, M5Cardputer.Display.height());
    return 1;
}

int l_buffered(lua_State *L) {
    bool on = lua_toboolean(L, 1);
    if (on && !s_canvas) {
        s_canvas = new M5Canvas(&M5Cardputer.Display);
        s_canvas->setColorDepth(8);  // 240x135 at 8 bits = 32 KB
        if (!s_canvas->createSprite(M5Cardputer.Display.width(), M5Cardputer.Display.height())) {
            delete s_canvas;
            s_canvas = nullptr;
            lua_pushboolean(L, false);
            return 1;
        }
        s_canvas->fillScreen(TFT_BLACK);
    } else if (!on && s_canvas) {
        s_canvas->deleteSprite();
        delete s_canvas;
        s_canvas = nullptr;
    }
    lua_pushboolean(L, on == (s_canvas != nullptr));
    return 1;
}

int l_show(lua_State *L) {
    if (s_canvas && !s_direct) s_canvas->pushSprite(0, 0);
    return 0;
}

// screen.direct(on): while on, drawing goes straight to the screen in full
// 16-bit color even if the app is buffered, and the buffer is kept for when
// it is turned off again. Freeing the buffer (screen.buffered(false)) to draw
// directly is no good for switching back and forth: the heap fragments and
// the 32 KB can't be had back.
int l_direct(lua_State *L) {
    s_direct = lua_toboolean(L, 1);
    return 0;
}

// screen.overdrawn(): true once after the firmware drew over the screen (the
// low-battery warning) and could not put the app's frame back, because the
// app draws straight to the screen. The app should redraw all of it.
int l_overdrawn(lua_State *L) {
    lua_pushboolean(L, s_overdrawn);
    s_overdrawn = false;
    return 1;
}

// screen.off_keys({names}): keys that reach the app while the screen is off,
// without waking it. Replaces the earlier list; nil or {} clears it.
int l_offKeys(lua_State *L) {
    if (lua_isnoneornil(L, 1)) {
        screen_off::clearAllowedKeys();
        return 0;
    }
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_Integer n = luaL_len(L, 1);
    uint8_t code;
    for (lua_Integer i = 1; i <= n; i++) {
        lua_geti(L, 1, i);
        const char *name = lua_tostring(L, -1);
        if (!name || !screen_off::keyCodeFor(name, code)) return luaL_argerror(L, 1, "unknown key name");
        lua_pop(L, 1);
    }
    screen_off::clearAllowedKeys();
    for (lua_Integer i = 1; i <= n; i++) {
        lua_geti(L, 1, i);
        screen_off::allowKey(lua_tostring(L, -1));
        lua_pop(L, 1);
    }
    return 0;
}

int l_brightness(lua_State *L) {
    // Below 255 this also starves the LED once the app uses it (GPIO38 powers
    // both; see the led section). Allowed on purpose: the app asked (ADR 0024).
    screen_off::setBrightness(constrain((int)luaL_checkinteger(L, 1), 0, 255));
    return 0;
}

// ------------------------------------------------------------------ keys ---

int l_keyDown(lua_State *L) {
    String name = luaL_checkstring(L, 1);
    auto &kb    = M5Cardputer.Keyboard;
    bool down   = false;
    if (name.length() == 1) {
        down = kb.isKeyPressed(name[0]);
    } else {
        auto ks = kb.keysState();
        // Arrow keys work with or without Fn (they are printed on ; , . /).
        if (name == "up") down = ks.up || kb.isKeyPressed(';');
        else if (name == "down") down = ks.down || kb.isKeyPressed('.');
        else if (name == "left") down = ks.left || kb.isKeyPressed(',');
        else if (name == "right") down = ks.right || kb.isKeyPressed('/');
        else if (name == "enter") down = ks.enter;
        else if (name == "space") down = ks.space || kb.isKeyPressed(' ');
        else if (name == "backspace") down = ks.backspace;
        else if (name == "tab") down = ks.tab;
        else if (name == "shift") down = ks.shift;
        else if (name == "ctrl") down = ks.ctrl;
        else if (name == "fn") down = ks.fn;
        else if (name == "alt") down = ks.alt;
        else if (name == "opt") down = ks.opt;
        else return luaL_argerror(L, 1, "unknown key name");
    }
    // While the screen is off (G0), only keys the app allowed are seen.
    lua_pushboolean(L, down && sys_input::keysForApp());
    return 1;
}

// ----------------------------------------------------------------- sound ---

int l_tone(lua_State *L) {
    int freq = luaL_checkinteger(L, 1);
    int ms   = luaL_optinteger(L, 2, 100);
    // The microphone shares the speaker's pins (ADR 0042): it stops for the
    // beep, and there is none while a clip is recorded or played.
    if (!mic_lab::beforeBeep(constrain(ms, 1, 10000))) return 0;
    M5Cardputer.Speaker.tone(constrain(freq, 20, 20000), constrain(ms, 1, 10000));
    return 0;
}

int l_volume(lua_State *L) {
    M5Cardputer.Speaker.setVolume(constrain((int)luaL_checkinteger(L, 1), 0, 255));
    return 0;
}

int l_stop(lua_State *L) {
    mic_lab::endPlaying();  // a clip needs its own way out (ADR 0042)
    M5Cardputer.Speaker.stop();
    return 0;
}

// ------------------------------------------------------------------- led ---
// The RGB LED (one WS2812 on GPIO21, driven by M5Unified as M5.Led). Nothing
// is sent to it until an app calls led.*; then cleanup() turns it off again.
//
// On the ADV, GPIO38 is both the backlight PWM (256 Hz) and the switch for
// the LED's power. Below full backlight the LED is powered only part of each
// 4 ms cycle and loses its color, so the first led.* call raises the
// backlight to 255 (ADR 0023). An app may lower it again with
// screen.brightness() and see what that does to the LED (ADR 0024). With the
// screen off (G0) the LED has no power at all.
//
// What goes to the LED takes the same path as before (M5Unified's code), but over
// a bus of ours, so that led.timing() can change the length of its bits
// (led_lab.cpp, ADR 0043).

constexpr uint8_t kLedBrightness = 64;  // each app starts here (M5Unified's default is 63)

// What the app last asked for, to log the LED going on and off in the event
// log (ADR 0027). Only on/off: apps may change the color every frame. `led_off`
// waits until the LED has stayed dark 1 s (ADR 0030), so a blinking LED is
// one `led_on` row, not two rows a second.
uint8_t s_ledR = 0, s_ledG = 0, s_ledB = 0, s_ledLevel = kLedBrightness;
LedLog s_ledLog;

void ledLogChange() {
    bool lit = (s_ledR || s_ledG || s_ledB) && s_ledLevel;
    if (!s_ledLog.changed(millis(), lit)) return;
    char d[20];  // the color and brightness it came on with
    snprintf(d, sizeof(d), "#%02x%02x%02x %u", s_ledR, s_ledG, s_ledB, (unsigned)s_ledLevel);
    events::log("led_on", d);
}

void ledTouch() {
    if (s_ledUsed) return;
    s_ledUsed  = true;
    s_ledR = s_ledG = s_ledB = 0;
    s_ledLevel = kLedBrightness;
    s_ledLog   = LedLog();
    screen_off::setBrightness(255);  // while off, kept for when it comes back on
    delay(5);                        // the new duty starts with the next PWM period
    led_lab::begin();
    M5.Led.setBrightness(kLedBrightness);
}

// led.set(r, g, b): 0..255 each; led.set(0, 0, 0) is off.
int l_ledSet(lua_State *L) {
    int r = constrain((int)luaL_checkinteger(L, 1), 0, 255);
    int g = constrain((int)luaL_checkinteger(L, 2), 0, 255);
    int b = constrain((int)luaL_checkinteger(L, 3), 0, 255);
    ledTouch();
    M5.Led.setAllColor((uint8_t)r, (uint8_t)g, (uint8_t)b);
    s_ledR = r, s_ledG = g, s_ledB = b;
    ledLogChange();
    return 0;
}

// led.brightness(0..255): scales the color set with led.set().
int l_ledBrightness(lua_State *L) {
    int level = constrain((int)luaL_checkinteger(L, 1), 0, 255);
    ledTouch();
    M5.Led.setBrightness((uint8_t)level);
    s_ledLevel = (uint8_t)level;
    ledLogChange();
    return 0;
}

int pushErr(lua_State *L, const char *err) {
    lua_pushnil(L);
    lua_pushstring(L, err);
    return 2;
}

// led.timing([zero_high, zero_low, one_high, one_low]) -> the four in use, ns | nil, err
// Sends nothing itself: the next led.set() uses them.
int l_ledTiming(lua_State *L) {
    ledTouch();
    if (lua_gettop(L) > 0) {
        long ns[4];
        for (int i = 0; i < 4; i++) ns[i] = (long)luaL_checkinteger(L, i + 1);
        const char *err = "";
        if (!led_lab::setTiming(ns, err)) return pushErr(L, err);
    }
    for (uint16_t ns : led_lab::timing().ns) lua_pushinteger(L, ns);
    return 4;
}

// ------------------------------------------------- backlight (low level) ---
// The LEDC PWM on GPIO38 itself, for apps/screenlab (issue #37, ADR 0032).
// backlight_lab.cpp owns the pin from the first call until the app exits
// (cleanup()) or calls screen.brightness() or backlight.default().

// `err` by reference: callers pass the call that sets it as `ok`, and C++ may
// read a plain argument before that call has run.
int pushOk(lua_State *L, bool ok, const char *const &err) {
    if (!ok) return pushErr(L, err);
    lua_pushboolean(L, true);
    return 1;
}

// backlight.pwm(freq_hz, bits, duty [, hpoint]) -> actual_freq_hz | nil, err
int l_blPwm(lua_State *L) {
    lua_Integer freq = luaL_checkinteger(L, 1), bits = luaL_checkinteger(L, 2);
    lua_Integer duty = luaL_checkinteger(L, 3), hpoint = luaL_optinteger(L, 4, 0);
    if (freq < 1 || bits < 1 || bits > 14 || duty < 0 || hpoint < 0) return pushErr(L, "out of range");
    uint32_t actual;
    const char *err = "";
    if (!backlight_lab::setPwm((uint32_t)freq, (uint8_t)bits, (uint32_t)duty, (uint32_t)hpoint, actual, err))
        return pushErr(L, err);
    lua_pushinteger(L, (lua_Integer)actual);
    return 1;
}

// backlight.fade(target_duty, ms) -> true | nil, err
int l_blFade(lua_State *L) {
    lua_Integer target = luaL_checkinteger(L, 1), ms = luaL_checkinteger(L, 2);
    const char *err = "";
    if (!backlight_lab::fade((uint32_t)max<lua_Integer>(0, target), (uint32_t)max<lua_Integer>(0, ms), err))
        return pushErr(L, err);
    lua_pushboolean(L, true);
    return 1;
}

int l_blGpio(lua_State *L) {
    backlight_lab::setGpio(lua_toboolean(L, 1));
    return 0;
}

int l_blInfo(lua_State *L) {
    auto i = backlight_lab::info();
    static const char *modes[] = {"default", "pwm", "high", "low"};
    lua_createtable(L, 0, 6);
    lua_pushstring(L, modes[(int)i.mode]);
    lua_setfield(L, -2, "mode");
    lua_pushinteger(L, (lua_Integer)i.freq);
    lua_setfield(L, -2, "freq");
    lua_pushinteger(L, i.bits);
    lua_setfield(L, -2, "bits");
    lua_pushinteger(L, (lua_Integer)i.duty);
    lua_setfield(L, -2, "duty");
    lua_pushinteger(L, (lua_Integer)i.hpoint);
    lua_setfield(L, -2, "hpoint");
    lua_pushboolean(L, i.fading);
    lua_setfield(L, -2, "fading");
    return 1;
}

int l_blDefault(lua_State *L) {
    backlight_lab::restore();
    return 0;
}

// ------------------------------------------------------- lcd (low level) ---
// The ST7789 panel's own settings (panel_lab.cpp, ADR 0032). cleanup() resets
// the panel if any were changed.

int l_lcdSleep(lua_State *L) { panel_lab::sleep(lua_toboolean(L, 1)); return 0; }
int l_lcdDisplay(lua_State *L) { panel_lab::display(lua_toboolean(L, 1)); return 0; }
int l_lcdIdle(lua_State *L) { panel_lab::idle(lua_toboolean(L, 1)); return 0; }
int l_lcdInvert(lua_State *L) { panel_lab::invert(lua_toboolean(L, 1)); return 0; }
int l_lcdPartial(lua_State *L) { panel_lab::partial(lua_toboolean(L, 1)); return 0; }

int l_lcdColorDepth(lua_State *L) {
    lua_Integer bits = luaL_checkinteger(L, 1);
    if (bits != 16 && bits != 18) return luaL_argerror(L, 1, "16 or 18");
    panel_lab::colorDepth((int)bits);
    return 0;
}

int l_lcdGamma(lua_State *L) {
    lua_Integer c = luaL_checkinteger(L, 1);
    if (c < 1 || c > 4) return luaL_argerror(L, 1, "1..4");
    panel_lab::gamma((int)c);
    return 0;
}

int l_lcdFrameRate(lua_State *L) {
    lua_Integer r = luaL_checkinteger(L, 1);
    if (r < 0 || r > 31) return luaL_argerror(L, 1, "0..31");
    panel_lab::frameRate((int)r);
    return 0;
}

int l_lcdPorch(lua_State *L) {
    lua_Integer back = luaL_checkinteger(L, 1), front = luaL_optinteger(L, 2, back);
    if (back < 1 || back > 127 || front < 1 || front > 127) return luaL_argerror(L, 1, "1..127");
    panel_lab::porch((int)back, (int)front);
    return 0;
}

int l_lcdSpiClock(lua_State *L) {
    lua_Integer hz = luaL_checkinteger(L, 1);
    if (hz < 1 || hz > 80000000) return luaL_argerror(L, 1, "1..80000000");
    lua_pushinteger(L, (lua_Integer)panel_lab::spiClock((uint32_t)hz));
    return 1;
}

int l_lcdStatus(lua_State *L) {
    lua_pushinteger(L, (lua_Integer)(int32_t)panel_lab::status());
    return 1;
}

int l_lcdRefreshHz(lua_State *L) {
    float hz = panel_lab::refreshHz();
    if (hz <= 0) lua_pushnil(L);
    else lua_pushnumber(L, hz);
    return 1;
}

int l_lcdReset(lua_State *L) {
    panel_lab::reset();
    return 0;
}

// ------------------------------------------------------------------- cpu ---
// The CPU clock and timed light sleep, for apps/cpulab (issue #51, ADR 0033).
// cleanup() puts 240 MHz back before anything else.

// cpu.freq(mhz) -> mhz | nil, err
int l_cpuFreq(lua_State *L) {
    lua_Integer mhz = luaL_checkinteger(L, 1);
    if (mhz < 1 || mhz > 1000) return pushErr(L, "not supported");
    const char *err = "";
    if (!cpu_lab::setFreq((uint32_t)mhz, err)) return pushErr(L, err);
    lua_pushinteger(L, (lua_Integer)cpu_lab::freqMhz());
    return 1;
}

// cpu.info() -> {mhz, apb_hz, xtal_mhz, supported}
int l_cpuInfo(lua_State *L) {
    lua_createtable(L, 0, 4);
    lua_pushinteger(L, (lua_Integer)cpu_lab::freqMhz());
    lua_setfield(L, -2, "mhz");
    lua_pushinteger(L, (lua_Integer)cpu_lab::apbHz());
    lua_setfield(L, -2, "apb_hz");
    lua_pushinteger(L, (lua_Integer)cpu_lab::xtalMhz());
    lua_setfield(L, -2, "xtal_mhz");
    lua_pushstring(L, cpu_lab::supported());
    lua_setfield(L, -2, "supported");
    return 1;
}

// cpu.light_sleep(ms) -> slept_us | nil, err
int l_cpuLightSleep(lua_State *L) {
    lua_Integer ms = luaL_checkinteger(L, 1);
    if (ms < 1 || ms > (lua_Integer)cpu_lab::kMaxSleepMs) return luaL_argerror(L, 1, "1..1000");
    uint32_t slept  = 0;
    const char *err = "";
    bool ok         = cpu_lab::lightSleep((uint32_t)ms, slept, err);
    boot_guard::tick();
    lua_host::touch();  // the sleep doesn't count toward the 3 s limit
    if (!ok) return pushErr(L, err);
    lua_pushinteger(L, (lua_Integer)slept);
    return 1;
}

int l_cpuDefault(lua_State *L) {
    cpu_lab::restore();
    return 0;
}

// ------------------------------------------------------------------- imu ---
// The BMI270 motion sensor, for apps/imulab (issue #54, ADR 0035). cleanup()
// sets it up again as at boot if the app changed anything.

// imu.accel(odr_hz, range_g, bwp, perf) -> true | nil, err
int l_imuAccel(lua_State *L) {
    int odr = imu_logic::odrCode((float)luaL_checknumber(L, 1), imu_logic::kAccOdrMin, imu_logic::kAccOdrMax);
    if (odr < 0) return luaL_argerror(L, 1, "0.78..1600 Hz");
    int range = imu_logic::accRangeCode((int)luaL_checkinteger(L, 2));
    if (range < 0) return luaL_argerror(L, 2, "2, 4, 8 or 16");
    lua_Integer bwp = luaL_checkinteger(L, 3);
    if (bwp < 0 || bwp > 7) return luaL_argerror(L, 3, "0..7");
    const char *err = "";
    return pushOk(L, imu_lab::setAccel(odr, range, (int)bwp, lua_toboolean(L, 4), err), err);
}

// imu.gyro(odr_hz, range_dps, bwp, perf, noise_perf) -> true | nil, err
int l_imuGyro(lua_State *L) {
    int odr = imu_logic::odrCode((float)luaL_checknumber(L, 1), imu_logic::kGyrOdrMin, imu_logic::kGyrOdrMax);
    if (odr < 0) return luaL_argerror(L, 1, "25..3200 Hz");
    int range = imu_logic::gyrRangeCode((int)luaL_checkinteger(L, 2));
    if (range < 0) return luaL_argerror(L, 2, "125, 250, 500, 1000 or 2000");
    lua_Integer bwp = luaL_checkinteger(L, 3);
    if (bwp < 0 || bwp > 3) return luaL_argerror(L, 3, "0..3");
    const char *err = "";
    return pushOk(L, imu_lab::setGyro(odr, range, (int)bwp, lua_toboolean(L, 4), lua_toboolean(L, 5), err), err);
}

// imu.power(acc, gyro [, temp [, power_save]]) -> true | nil, err
int l_imuPower(lua_State *L) {
    bool temp = lua_isnoneornil(L, 3) ? true : lua_toboolean(L, 3);
    const char *err = "";
    return pushOk(L, imu_lab::setPower(lua_toboolean(L, 1), lua_toboolean(L, 2), temp, lua_toboolean(L, 4), err),
                  err);
}

// imu.feature("steps" | "motion", on) -> true | nil, err
int l_imuFeature(lua_State *L) {
    static const char *const names[] = {"steps", "motion", nullptr};
    int f           = luaL_checkoption(L, 1, nullptr, names);
    const char *err = "";
    return pushOk(L, imu_lab::setFeature((imu_lab::Feature)f, lua_toboolean(L, 2), err), err);
}

// imu.read() -> ax, ay, az, gx, gy, gz | nil, err
int l_imuRead(lua_State *L) {
    float a[3], g[3];
    const char *err = "";
    if (!imu_lab::read(a, g, err)) return pushErr(L, err);
    for (float v : a) lua_pushnumber(L, v);
    for (float v : g) lua_pushnumber(L, v);
    return 6;
}

// imu.temp() -> celsius | nil
int l_imuTemp(lua_State *L) {
    float c;
    if (imu_lab::temp(c)) lua_pushnumber(L, c);
    else lua_pushnil(L);
    return 1;
}

// imu.events() -> steps, moved, still | nil, err
int l_imuEvents(lua_State *L) {
    uint32_t steps;
    bool moved, still;
    const char *err = "";
    if (!imu_lab::events(steps, moved, still, err)) return pushErr(L, err);
    lua_pushinteger(L, (lua_Integer)steps);
    lua_pushboolean(L, moved);
    lua_pushboolean(L, still);
    return 3;
}

void setBool(lua_State *L, const char *k, bool v) {
    lua_pushboolean(L, v);
    lua_setfield(L, -2, k);
}

void setInt(lua_State *L, const char *k, lua_Integer v) {
    lua_pushinteger(L, v);
    lua_setfield(L, -2, k);
}

// imu.info() -> {...} | nil, err (fields in docs/APP_API.md)
int l_imuInfo(lua_State *L) {
    imu_lab::Info i;
    const char *err = "";
    if (!imu_lab::info(i, err)) return pushErr(L, err);
    lua_createtable(L, 0, 20);
    lua_pushstring(L, "BMI270");
    lua_setfield(L, -2, "chip");
    setInt(L, "addr", i.addr);
    setInt(L, "chip_id", i.chipId);
    setBool(L, "acc", i.pwrCtrl & 0x04);
    setBool(L, "gyro", i.pwrCtrl & 0x02);
    setBool(L, "temp", i.pwrCtrl & 0x08);
    setBool(L, "power_save", i.pwrConf & 0x01);
    lua_pushnumber(L, imu_logic::kOdrHz[i.accConf & 0x0F]);
    lua_setfield(L, -2, "acc_odr");
    setInt(L, "acc_range", imu_logic::kAccRangeG[i.accRange & 3]);
    setInt(L, "acc_bwp", (i.accConf >> 4) & 7);
    setBool(L, "acc_perf", i.accConf & 0x80);
    lua_pushnumber(L, imu_logic::kOdrHz[i.gyrConf & 0x0F]);
    lua_setfield(L, -2, "gyro_odr");
    int gr = i.gyrRange & 7;
    setInt(L, "gyro_range", gr < 5 ? imu_logic::kGyrRangeDps[gr] : 125);
    setInt(L, "gyro_bwp", (i.gyrConf >> 4) & 3);
    setBool(L, "gyro_perf", i.gyrConf & 0x80);
    setBool(L, "gyro_noise", i.gyrConf & 0x40);
    setBool(L, "steps", i.steps);
    setBool(L, "motion", i.motion);
    setInt(L, "err", i.errReg);
    setInt(L, "status", i.status);
    return 1;
}

// imu.reset() -> true | nil, err
int l_imuReset(lua_State *L) {
    const char *err = "";
    bool ok = imu_lab::reset(err);
    lua_host::touch();  // the config upload takes a moment
    return pushOk(L, ok, err);
}

// ------------------------------------------------------------------ lora ---
// The SX1262 LoRa radio on M5Stack's LoRa cap, for apps/loralab (ADR 0036).
// Off until lora.start(); cleanup() puts it back to sleep.

// lora.start() -> true | nil, err
int l_loraStart(lua_State *L) {
    const char *err = "";
    bool ok = lora_lab::start(err);
    lua_host::touch();
    return pushOk(L, ok, err);
}

int l_loraStop(lua_State *) {
    lora_lab::stop();
    return 0;
}

// lora.set(name, value) -> true | nil, err
int l_loraSet(lua_State *L) {
    auto k = (lora_logic::Key)luaL_checkoption(L, 1, nullptr, lora_logic::kKeyNames);
    double v = lua_isboolean(L, 2) ? lua_toboolean(L, 2) : (double)luaL_checknumber(L, 2);
    if (!lora_logic::valid(k, v)) return pushErr(L, "out of range");
    const char *err = "";
    return pushOk(L, lora_lab::set(k, v, err), err);
}

int l_loraReceive(lua_State *L) {
    const char *err = "";
    return pushOk(L, lora_lab::receive(err), err);
}

int l_loraStandby(lua_State *L) {
    const char *err = "";
    return pushOk(L, lora_lab::standby(err), err);
}

// lora.rssi() -> dbm | nil, err
int l_loraRssi(lua_State *L) {
    float dbm;
    const char *err = "";
    if (!lora_lab::rssi(dbm, err)) return pushErr(L, err);
    lua_pushnumber(L, dbm);
    return 1;
}

// lora.sweep(start_mhz, step_mhz, count [, dwell_us]) -> {dbm, ...} | nil, err
int l_loraSweep(lua_State *L) {
    float start = luaL_checknumber(L, 1), step = luaL_checknumber(L, 2);
    lua_Integer n = luaL_checkinteger(L, 3), dwell = luaL_optinteger(L, 4, 1000);
    if (n < 1 || n > lora_lab::kMaxSweep) return luaL_argerror(L, 3, "1..32");
    if (dwell < 100 || dwell > 10000) return luaL_argerror(L, 4, "100..10000");
    if (!lora_logic::valid(lora_logic::kFreq, start) ||
        !lora_logic::valid(lora_logic::kFreq, start + step * (n - 1)))
        return pushErr(L, "out of range");
    float dbm[lora_lab::kMaxSweep];
    const char *err = "";
    if (!lora_lab::sweep(start, step, (int)n, (uint32_t)dwell, dbm, err)) return pushErr(L, err);
    lua_createtable(L, (int)n, 0);
    for (int i = 0; i < n; i++) {
        lua_pushnumber(L, dbm[i]);
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}

void setNum(lua_State *L, const char *k, lua_Number v) {
    lua_pushnumber(L, v);
    lua_setfield(L, -2, k);
}

void setStr(lua_State *L, const char *k, const char *v) {
    lua_pushstring(L, v);
    lua_setfield(L, -2, k);
}

// lora.packet() -> data, {...} | nil
int l_loraPacket(lua_State *L) {
    const lora_lab::Packet *p = lora_lab::takePacket();
    if (!p) {
        lua_pushnil(L);
        return 1;
    }
    lua_pushlstring(L, (const char *)p->data, p->len);
    lua_createtable(L, 0, 6);
    setNum(L, "rssi", p->rssi);
    setNum(L, "snr", p->snr);
    setNum(L, "signal", p->signal);
    setNum(L, "freq_error", p->freqErr);
    setBool(L, "crc_ok", p->crcOk);
    setInt(L, "ms", (lua_Integer)p->ms);
    return 2;
}

// lora.airtime(bytes) -> ms, with the settings now
int l_loraAirtime(lua_State *L) {
    lua_Integer n = luaL_checkinteger(L, 1);
    if (n < 1 || n > lora_logic::kMaxLen) return luaL_argerror(L, 1, "1..255");
    lua_pushnumber(L, (lua_Number)lora_logic::airMs(lora_lab::settings(), (int)n));
    return 1;
}

// lora.arm(on [, no_switch]) -> true | nil, err
int l_loraArm(lua_State *L) {
    const char *err = "";
    return pushOk(L, lora_lab::arm(lua_toboolean(L, 1), lua_toboolean(L, 2), err), err);
}

// lora.send(data) -> airtime_ms | nil, err
int l_loraSend(lua_State *L) {
    size_t len;
    const char *data = luaL_checklstring(L, 1, &len);
    float ms;
    const char *err = "";
    if (len > (size_t)lora_logic::kMaxLen) return pushErr(L, "1 to 255 bytes");
    if (!lora_lab::send((const uint8_t *)data, (int)len, ms, err)) return pushErr(L, err);
    lua_pushnumber(L, ms);
    return 1;
}

// lora.status() -> {...} (fields in docs/APP_API.md)
int l_loraStatus(lua_State *L) {
    lora_lab::Status s = lora_lab::status();
    lua_createtable(L, 0, 13);
    setStr(L, "mode", s.mode);
    setStr(L, "chip_mode", s.chipMode);
    setInt(L, "raw", s.raw);
    setInt(L, "errors", s.errors);
    setBool(L, "armed", lora_lab::armed());
    setInt(L, "preambles", s.preambles);
    setInt(L, "headers", s.headers);
    setInt(L, "header_errors", s.headerErrs);
    setInt(L, "crc_errors", s.crcErrs);
    setInt(L, "packets", s.packets);
    setInt(L, "dropped", s.dropped);
    setInt(L, "sent", s.sent);
    setInt(L, "send_errors", s.sendErrs);
    return 1;
}

// lora.info() -> {...} | nil, err
int l_loraInfo(lua_State *L) {
    if (!lora_lab::started()) return pushErr(L, "not started");
    const lora_logic::Settings &s = lora_lab::settings();
    lua_createtable(L, 0, 15);
    setStr(L, "chip", "SX1262");
    setStr(L, "version", lora_lab::info().version);
    setStr(L, "module", lora_lab::info().module);
    setNum(L, "freq", s.freq);
    setNum(L, "bw", s.bw);
    setInt(L, "sf", s.sf);
    setInt(L, "cr", s.cr);
    setInt(L, "sync", s.sync);
    setInt(L, "preamble", s.preamble);
    setBool(L, "crc", s.crc);
    setBool(L, "iq", s.iq);
    setBool(L, "boost", s.boost);
    setInt(L, "ldro", s.ldro);
    setBool(L, "ldro_on", lora_logic::ldroOn(s));
    setInt(L, "power", s.power);
    setInt(L, "ocp", s.ocp);
    return 1;
}

// lora.registers(addr [, count]) -> string of bytes | nil, err
int l_loraRegisters(lua_State *L) {
    lua_Integer addr = luaL_checkinteger(L, 1), n = luaL_optinteger(L, 2, 1);
    if (addr < 0 || addr > 0x0FFF) return luaL_argerror(L, 1, "0..0xFFF");
    if (n < 1 || n > 16) return luaL_argerror(L, 2, "1..16");
    uint8_t buf[16];
    const char *err = "";
    if (!lora_lab::readRegs((uint16_t)addr, buf, (int)n, err)) return pushErr(L, err);
    lua_pushlstring(L, (const char *)buf, (size_t)n);
    return 1;
}

// ------------------------------------------------------------------- mic ---
// The built-in microphone, for apps/miclab (issue #53, ADR 0042). Off until
// mic.start(); cleanup() switches it off and puts the codec's settings back.
// Only mic.record() saves sound, in a folder that file sync doesn't upload.

// mic.start() -> true | nil, err
int l_micStart(lua_State *L) {
    const char *err = "";
    bool ok = mic_lab::start(err);
    return pushOk(L, ok, err);
}

int l_micStop(lua_State *L) {
    mic_lab::stop();
    return 0;
}

// mic.pause(on) -> true | nil, err
int l_micPause(lua_State *L) {
    const char *err = "";
    bool ok = mic_lab::pause(lua_toboolean(L, 1), err);
    return pushOk(L, ok, err);
}

// mic.set(name, value) -> true | nil, err (names in docs/APP_API.md)
int l_micSet(lua_State *L) {
    auto k = (mic_logic::Key)luaL_checkoption(L, 1, nullptr, mic_logic::kKeyNames);
    double v = lua_isboolean(L, 2) ? lua_toboolean(L, 2) : (double)luaL_checknumber(L, 2);
    const char *err = "";
    bool ok = mic_lab::set(k, v, err);
    return pushOk(L, ok, err);
}

// mic.settings() -> {...}
int l_micSettings(lua_State *L) {
    const mic_logic::Settings &s = mic_lab::settings();
    lua_newtable(L);
    setInt(L, "gain", s.gain);
    setInt(L, "scale", s.scale);
    setNum(L, "volume", s.volume);
    setInt(L, "rate", s.rate);
    setBool(L, "low_cut", s.lowCut);
    setInt(L, "cut1", s.cut1);
    setInt(L, "cut2", s.cut2);
    setBool(L, "auto", s.autoGain);
    setInt(L, "auto_max", s.autoMax);
    setInt(L, "auto_min", s.autoMin);
    setInt(L, "auto_step", s.autoStep);
    setInt(L, "gate", s.gate);
    setInt(L, "gate_wait", s.gateWait);
    setBool(L, "low_power", s.lowPower);
    return 1;
}

// mic.status() -> {state, silent, lost, name, error, ms, total_ms, kb, peak, clipped}
int l_micStatus(lua_State *L) {
    static const char *const kStates[] = {"off", "starting", "listening", "paused", "recording", "playing"};
    mic_lab::Status s = mic_lab::status();
    lua_newtable(L);
    setStr(L, "state", kStates[s.state]);
    setBool(L, "silent", s.silent);
    setInt(L, "lost", s.lost);
    setStr(L, "name", s.name);
    setStr(L, "error", s.error);
    if (s.state == mic_lab::kRecording) {
        setInt(L, "ms", s.ms);
        setInt(L, "kb", s.kb);
        setNum(L, "peak", s.peak);
        setInt(L, "clipped", s.clipped);
    } else if (s.state == mic_lab::kPlaying) {
        setInt(L, "ms", s.ms);
        setInt(L, "total_ms", s.totalMs);
    }
    return 1;
}

// mic.level() -> {rms, weighted, peak, offset, lo, hi, clipped} | nil
int l_micLevel(lua_State *L) {
    mic_lab::Level v;
    if (!mic_lab::level(v)) return 0;
    lua_newtable(L);
    setNum(L, "rms", v.rms);
    setNum(L, "weighted", v.weighted);
    setNum(L, "peak", v.peak);
    setNum(L, "offset", v.offset);
    setInt(L, "lo", v.lo);
    setInt(L, "hi", v.hi);
    setInt(L, "clipped", v.clipped);
    return 1;
}

// mic.wave(count [, every [, still]]) -> samples as a string, 2 bytes each | nil
int l_micWave(lua_State *L) {
    lua_Integer n = luaL_checkinteger(L, 1), every = luaL_optinteger(L, 2, 1);
    if (n < 1 || n > mic_logic::kFft) return luaL_argerror(L, 1, "1..1024");
    if (every < 1 || every > mic_logic::kFft / n) return luaL_argerror(L, 2, "count x every is at most 1024");
    const int16_t *x = mic_lab::newest();
    if (!x) return 0;
    int room = mic_logic::kFft - (int)(n * every), at = room;
    if (lua_toboolean(L, 3)) {
        float mid = 0;
        for (int i = 0; i < mic_logic::kFft; i++) mid += x[i];
        at = mic_logic::trigger(x, room, mid / mic_logic::kFft);
    }
    luaL_Buffer b;
    char *out = luaL_buffinitsize(L, &b, (size_t)n * 2);
    for (int i = 0; i < n; i++) memcpy(out + 2 * i, x + at + i * every, 2);  // both sides are little-endian
    luaL_pushresultsize(&b, (size_t)n * 2);
    return 1;
}

// mic.spectrum(bands) -> a byte per band | nil
int l_micSpectrum(lua_State *L) {
    lua_Integer n = luaL_checkinteger(L, 1);
    if (n < 1 || n > mic_logic::kBins) return luaL_argerror(L, 1, "1..512");
    const float *p = mic_lab::spectrum();
    if (!p) return 0;
    luaL_Buffer b;
    char *out = luaL_buffinitsize(L, &b, (size_t)n);
    mic_logic::bands(p, (int)n, (uint8_t *)out);
    luaL_pushresultsize(&b, (size_t)n);
    return 1;
}

// mic.tone([from_hz]) -> hz, dbfs | nil
int l_micTone(lua_State *L) {
    lua_Number from = luaL_optnumber(L, 1, 60);
    if (!(from >= 0 && from <= 3000)) return luaL_argerror(L, 1, "0..3000");
    const float *p = mic_lab::spectrum();
    float hz, level;
    if (!p || !mic_logic::strongest(p, mic_lab::settings().rate, from, hz, level)) return 0;
    lua_pushnumber(L, hz);
    lua_pushnumber(L, level);
    return 2;
}

// mic.registers(addr [, count]) -> bytes | nil, err
int l_micRegisters(lua_State *L) {
    lua_Integer addr = luaL_checkinteger(L, 1), n = luaL_optinteger(L, 2, 1);
    if (addr < 0 || addr > 0xFF) return luaL_argerror(L, 1, "0..0xFF");
    if (n < 1 || n > 16 || addr + n > 0x100) return luaL_argerror(L, 2, "1..16");
    uint8_t buf[16];
    const char *err = "";
    if (!mic_lab::registers((uint8_t)addr, buf, (size_t)n, err)) return pushErr(L, err);
    lua_pushlstring(L, (const char *)buf, (size_t)n);
    return 1;
}

// mic.record() -> name | nil, err
// mic.record(false [, erase]) -> true | nil, err
int l_micRecord(lua_State *L) {
    const char *err = "";
    if (!lua_isnoneornil(L, 1) && !lua_toboolean(L, 1)) {
        bool ok = mic_lab::endRecording(!lua_toboolean(L, 2), err);
        return pushOk(L, ok, err);
    }
    if (!mic_lab::record(err)) return pushErr(L, err);
    lua_pushstring(L, mic_lab::status().name);
    return 1;
}

// mic.clips() -> {{name, ms, kb, rate, gain, auto, peak, lost}, ...}, count, kb
int l_micClips(lua_State *L) {
    int all;
    uint32_t kb;
    int n = mic_lab::scan(all, kb);
    lua_createtable(L, n, 0);
    for (int i = 0; i < n; i++) {
        mic_lab::ClipInfo c;
        if (!mic_lab::clip(i, c)) break;
        char name[32];
        mic_logic::makeName(name, sizeof(name), c.boot, c.number);
        lua_createtable(L, 0, 8);
        setStr(L, "name", name);
        setInt(L, "ms", c.clip.ms());
        setInt(L, "kb", (mic_logic::kHeader + c.clip.bytes + 1023) / 1024);
        setInt(L, "rate", c.clip.rate);
        setNum(L, "gain", c.clip.gain / 10.0f);
        setBool(L, "auto", c.clip.autoGain);
        setNum(L, "peak", mic_logic::byteDb(c.clip.peak));
        setInt(L, "lost", c.clip.lost);
        lua_rawseti(L, -2, i + 1);
    }
    lua_pushinteger(L, all);
    lua_pushinteger(L, kb);
    return 3;
}

// mic.envelope([name]) -> a byte per 1/234 of 10 s | nil. No name: the
// recording that runs.
int l_micEnvelope(lua_State *L) {
    if (lua_isnoneornil(L, 1)) {
        const mic_logic::Clip *now = mic_lab::recording();
        if (!now) return 0;
        lua_pushlstring(L, (const char *)now->envelope, (size_t)now->steps());
        return 1;
    }
    mic_lab::ClipInfo c;
    if (!mic_lab::find(luaL_checkstring(L, 1), c)) return 0;
    lua_pushlstring(L, (const char *)c.clip.envelope, (size_t)c.clip.steps());
    return 1;
}

// mic.play(name [, boost_db]) -> true | nil, err; mic.play() stops
int l_micPlay(lua_State *L) {
    if (lua_isnoneornil(L, 1)) {
        mic_lab::endPlaying();
        lua_pushboolean(L, true);
        return 1;
    }
    const char *name = luaL_checkstring(L, 1);
    lua_Number boost = luaL_optnumber(L, 2, 0);
    if (!(boost >= 0 && boost <= mic_lab::kMaxBoost)) return luaL_argerror(L, 2, "0..48");
    const char *err = "";
    bool ok = mic_lab::play(name, boost, err);
    return pushOk(L, ok, err);
}

// mic.erase(name) -> true | nil, err
int l_micErase(lua_State *L) {
    const char *err = "";
    bool ok = mic_lab::erase(luaL_checkstring(L, 1), err);
    return pushOk(L, ok, err);
}

// mic.erase_all() -> how many | nil, err. A function of its own, so that a
// missing name can't erase everything.
int l_micEraseAll(lua_State *L) {
    const char *err = "";
    int n = mic_lab::eraseAll(err);
    if (n < 0) return pushErr(L, err);
    lua_pushinteger(L, n);
    return 1;
}

// ------------------------------------------------------------------- gps ---
// The GPS receiver on the same cap, for apps/gpslab (ADR 0039). Closed until
// gps.start(); cleanup() closes it again. There is no way to send it anything
// but the settings: other commands could switch on satellite systems the US
// doesn't allow, or change its own memory.

// gps.start() -> true | nil, err
int l_gpsStart(lua_State *L) {
    const char *err = "";
    gps_assist::usedBy(lua_host::appFolder());
    bool ok = gps_lab::start(err);
    return pushOk(L, ok, err);
}

// gps.assist() -> {on, place, satellites, age_min, sent, accepted, why}
// gps.assist(on) -> true | nil, err
int l_gpsAssist(lua_State *L) {
    if (!lua_isnoneornil(L, 1)) {
        luaL_checktype(L, 1, LUA_TBOOLEAN);
        const char *err = "";
        bool ok = gps_assist::setOn(lua_toboolean(L, 1), err);
        return pushOk(L, ok, err);
    }
    gps_assist::Info i = gps_assist::info();
    gps_lab::Status st = gps_lab::status();
    lua_createtable(L, 0, 7);
    setBool(L, "on", i.on);
    setBool(L, "place", i.place);
    setInt(L, "satellites", i.satellites);
    if (i.ageMin >= 0) setInt(L, "age_min", i.ageMin);
    setInt(L, "sent", st.orbitsSent);
    setInt(L, "accepted", st.orbitsTaken);
    setStr(L, "why", st.assistWhy);
    return 1;
}

int l_gpsStop(lua_State *) {
    gps_lab::stop();
    return 0;
}

// gps.set(name, value) -> true | nil, err
int l_gpsSet(lua_State *L) {
    auto k = (gps_logic::Key)luaL_checkoption(L, 1, nullptr, gps_logic::kKeyNames);
    double v = lua_isboolean(L, 2) ? lua_toboolean(L, 2) : (double)luaL_checknumber(L, 2);
    if (!gps_logic::valid(k, v)) return pushErr(L, "out of range");
    const char *err = "";
    bool ok = gps_lab::set(k, (int)v, err);
    return pushOk(L, ok, err);
}

// gps.settings() -> {...} | nil, err
int l_gpsSettings(lua_State *L) {
    if (!gps_lab::started()) return pushErr(L, "not started");
    lua_createtable(L, 0, gps_logic::kKeys);
    for (int k = 0; k < gps_logic::kKeys; k++) {
        int v;
        if (!gps_lab::get((gps_logic::Key)k, v)) continue;
        if (k <= gps_logic::kKeyWaas) setBool(L, gps_logic::kKeyNames[k], v);
        else setInt(L, gps_logic::kKeyNames[k], v);
    }
    return 1;
}

// gps.restart("hot" | "warm" | "cold") -> true | nil, err
int l_gpsRestart(lua_State *L) {
    static const char *const kinds[] = {"hot", "warm", "cold", nullptr};
    int kind = luaL_checkoption(L, 1, nullptr, kinds);
    const char *err = "";
    bool ok = gps_lab::restart(kind, err);
    return pushOk(L, ok, err);
}

void setKnown(lua_State *L, const char *k, float v) {
    if (v == v) setNum(L, k, v);
}

// gps.fix() -> {...} | nil (none reported in the last 3 s)
int l_gpsFix(lua_State *L) {
    gps_lab::Status st = gps_lab::status();
    if (st.fixAgeMs > 3000) {
        lua_pushnil(L);
        return 1;
    }
    const gps_logic::Fix &f = gps_lab::fix();
    lua_createtable(L, 0, 23);
    setInt(L, "seq", (lua_Integer)gps_lab::model().seq);
    setBool(L, "valid", f.valid);
    setBool(L, "held", st.held);
    setInt(L, "quality", f.quality);
    char mode[2] = {f.mode, 0};
    setStr(L, "mode", mode);
    setInt(L, "dims", f.dims);
    setInt(L, "used", f.used);
    setInt(L, "age_ms", (lua_Integer)st.fixAgeMs);
    if (f.valid) {
        setInt(L, "lat_e7", f.lat);
        setInt(L, "lon_e7", f.lon);
        setKnown(L, "alt", f.alt);
        setKnown(L, "geoid", f.geoid);
        setKnown(L, "speed", f.speed);
        setKnown(L, "course", f.course);
        setKnown(L, "rms", f.rms);
        setKnown(L, "err_lat", f.errLat);
        setKnown(L, "err_lon", f.errLon);
        setKnown(L, "err_alt", f.errAlt);
    }
    setKnown(L, "pdop", f.pdop);
    setKnown(L, "hdop", f.hdop);
    setKnown(L, "vdop", f.vdop);
    char b[16];
    if (f.hour >= 0) {
        snprintf(b, sizeof(b), "%02d:%02d:%02d", f.hour, f.minute, f.second);
        setStr(L, "time", b);
    }
    if (f.year) {
        snprintf(b, sizeof(b), "%04d-%02d-%02d", f.year, f.month, f.day);
        setStr(L, "date", b);
    }
    return 1;
}

// gps.sats() -> {{sys, id, elev, az, cn0, used}, ...}
int l_gpsSats(lua_State *L) {
    gps_logic::Sat sats[gps_logic::kMaxSats];
    bool used[gps_logic::kMaxSats];
    int n = gps_lab::satellites(sats, used);
    lua_createtable(L, n, 0);
    for (int i = 0; i < n; i++) {
        const gps_logic::Sat &s = sats[i];
        lua_createtable(L, 0, 6);
        setStr(L, "sys", gps_logic::kSysNames[s.sys]);
        setInt(L, "id", s.sys == gps_logic::kSbas ? s.id + gps_logic::kSbasOffset : s.id);
        if (s.elev >= 0) setInt(L, "elev", s.elev);
        if (s.azim >= 0) setInt(L, "az", s.azim);
        setInt(L, "cn0", s.cn0);
        setBool(L, "used", used[i]);
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}

// gps.line() -> text, kind | nil
int l_gpsLine(lua_State *L) {
    const gps_lab::Line *l = gps_lab::takeLine();
    if (!l) {
        lua_pushnil(L);
        return 1;
    }
    lua_pushstring(L, l->text);
    lua_pushstring(L, l->kind == '>' ? "sent" : l->kind == '!' ? "damaged" : "ok");
    return 2;
}

// gps.status() -> {...} (fields in docs/APP_API.md)
int l_gpsStatus(lua_State *L) {
    gps_lab::Status s = gps_lab::status();
    lua_createtable(L, 0, 12);
    setStr(L, "state", s.state);
    setBool(L, "busy", s.busy);
    setBool(L, "held", s.held);
    setInt(L, "baud", s.baud);
    setInt(L, "bytes", s.bytes);
    setInt(L, "lines", s.lines);
    setInt(L, "damaged", s.badLines);
    setInt(L, "blocked", s.blocked);
    setInt(L, "refused", s.refused);
    setInt(L, "unanswered", s.unanswered);
    if (s.firstFixMs) setInt(L, "first_fix_ms", s.firstFixMs);
    setInt(L, "since_ms", s.sinceStartMs);
    return 1;
}

// gps.info() -> {...} | nil, err
int l_gpsInfo(lua_State *L) {
    if (!gps_lab::started()) return pushErr(L, "not started");
    const gps_logic::Model &m = gps_lab::model();
    lua_createtable(L, 0, 6);
    setStr(L, "software", m.software);
    setStr(L, "hardware", m.hardware);
    setStr(L, "chip", m.chip);
    setStr(L, "systems", m.systems);
    setStr(L, "signals", m.signals);
    setStr(L, "antenna", m.antenna);
    return 1;
}

// ------------------------------------------------------------------ wifi ---
// Wi-Fi radio settings and readings, for apps/wifilab (issue #52, ADR 0034).
// cleanup() turns the radio off if the app changed a setting; the home screen
// then starts it again with the firmware's own settings.

// Every function here needs a "-- network:" line: without one the radio
// stays off, and no memory is kept back for it.
bool needNetwork(lua_State *L) { return lua_host::network() != memory_policy::Network::None; }

// wifi.radio(on) -> true | nil, err
int l_wifiRadio(lua_State *L) {
    bool on = lua_toboolean(L, 1);
    if (!needNetwork(L)) return pushErr(L, "network not declared");
    const char *err = "";
    espnow_lab::stop();  // it has the radio without a network (ADR 0052)
    if (!on) {
        wifi_lab::radioOff();
        return pushOk(L, true, err);
    }
    return pushOk(L, wifi_lab::radioOn(err), err);
}

// wifi.tx_power(dbm) -> dbm now | nil, err   (2..21, in steps of 0.25)
int l_wifiTxPower(lua_State *L) {
    lua_Number dbm  = luaL_checknumber(L, 1);
    const char *err = "";
    if (!(dbm >= 2 && dbm <= 21)) return pushErr(L, "out of range");
    if (!wifi_lab::setTxPower((int)(dbm * 4 + 0.5), err)) return pushErr(L, err);
    lua_pushnumber(L, wifi_lab::info().txQuarterDbm / 4.0);
    return 1;
}

int checkOption(lua_State *L, int idx, const char *const *names) {
    return luaL_checkoption(L, idx, nullptr, names);
}

// wifi.power_save("none" | "min" | "max") -> true | nil, err
int l_wifiPowerSave(lua_State *L) {
    static const char *const names[] = {"none", "min", "max", nullptr};
    const char *err = "";
    return pushOk(L, wifi_lab::setPowerSave(checkOption(L, 1, names), err), err);
}

// wifi.protocol("b" | "bg" | "bgn") -> true | nil, err
int l_wifiProtocol(lua_State *L) {
    static const char *const names[] = {"b", "bg", "bgn", nullptr};
    const char *err = "";
    return pushOk(L, wifi_lab::setProtocol(checkOption(L, 1, names), err), err);
}

// wifi.bandwidth(20 | 40) -> true | nil, err
int l_wifiBandwidth(lua_State *L) {
    lua_Integer mhz = luaL_checkinteger(L, 1);
    if (mhz != 20 && mhz != 40) return luaL_argerror(L, 1, "20 or 40");
    const char *err = "";
    return pushOk(L, wifi_lab::setBandwidth((int)mhz, err), err);
}

// wifi.listen_interval(beacons) -> true | nil, err
int l_wifiListen(lua_State *L) {
    lua_Integer n = luaL_checkinteger(L, 1);
    if (n < 1 || n > wifi_lab::kMaxListen) return luaL_argerror(L, 1, "1..100");
    const char *err = "";
    return pushOk(L, wifi_lab::setListenInterval((int)n, err), err);
}

int l_wifiReconnect(lua_State *L) {
    const char *err = "";
    if (espnow_lab::isOn()) return pushErr(L, "esp-now is on");
    return pushOk(L, wifi_lab::reconnect(err), err);
}

void setIp(lua_State *L, const char *key, uint32_t ip) {
    if (!ip) return;
    lua_pushstring(L, IPAddress(ip).toString().c_str());
    lua_setfield(L, -2, key);
}

// wifi.info() -> {on, connected, ssid, rssi, channel, link_bw, phy,
//                 tx_dbm, power_save, protocol, bandwidth, listen_interval, ip, gateway,
//                 drops, joins, last_reason, rejoin_ms}
int l_wifiInfo(lua_State *L) {
    static const char *const ps[]    = {"none", "min", "max"};
    static const char *const proto[] = {"b", "bg", "bgn"};
    wifi_lab::Info i = wifi_lab::info();
    lua_createtable(L, 0, 18);
    lua_pushboolean(L, i.on);
    lua_setfield(L, -2, "on");
    lua_pushboolean(L, i.connected);
    lua_setfield(L, -2, "connected");
    lua_pushinteger(L, i.drops);
    lua_setfield(L, -2, "drops");
    lua_pushinteger(L, i.joins);
    lua_setfield(L, -2, "joins");
    lua_pushinteger(L, i.lastReason);
    lua_setfield(L, -2, "last_reason");
    lua_pushinteger(L, i.rejoinMs);
    lua_setfield(L, -2, "rejoin_ms");
    if (i.on) {
        if (i.txQuarterDbm >= 0) {
            lua_pushnumber(L, i.txQuarterDbm / 4.0);
            lua_setfield(L, -2, "tx_dbm");
        }
        if (i.ps >= 0) {
            lua_pushstring(L, ps[i.ps]);
            lua_setfield(L, -2, "power_save");
        }
        lua_pushstring(L, i.protocol >= 0 ? proto[i.protocol] : "other");
        lua_setfield(L, -2, "protocol");
        lua_pushinteger(L, i.bandwidth);
        lua_setfield(L, -2, "bandwidth");
        lua_pushinteger(L, i.listen);
        lua_setfield(L, -2, "listen_interval");
    }
    if (i.connected) {
        lua_pushstring(L, i.ssid);
        lua_setfield(L, -2, "ssid");
        lua_pushinteger(L, i.rssi);
        lua_setfield(L, -2, "rssi");
        lua_pushinteger(L, i.channel);
        lua_setfield(L, -2, "channel");
        lua_pushinteger(L, i.linkBw);
        lua_setfield(L, -2, "link_bw");
        lua_pushstring(L, i.phy);
        lua_setfield(L, -2, "phy");
        setIp(L, "ip", i.ip);
        setIp(L, "gateway", i.gateway);
    }
    return 1;
}

// wifi.scan() -> true | nil, err   (starts a scan; results from wifi.scan_result())
int l_wifiScan(lua_State *L) {
    const char *err = "";
    return pushOk(L, wifi_lab::scanStart(err), err);
}

// wifi.scan_result() -> {{ssid, rssi, channel}, ...} | nil, "running" | nil, "no scan"
int l_wifiScanResult(lua_State *L) {
    constexpr int kMax = 16;
    wifi_lab::Net nets[kMax];
    int n = wifi_lab::scanResult(nets, kMax);
    if (n == -1) return pushErr(L, "running");
    if (n < 0) return pushErr(L, "no scan");
    lua_createtable(L, n, 0);
    for (int k = 0; k < n; k++) {
        lua_createtable(L, 0, 3);
        lua_pushstring(L, nets[k].ssid);
        lua_setfield(L, -2, "ssid");
        lua_pushinteger(L, nets[k].rssi);
        lua_setfield(L, -2, "rssi");
        lua_pushinteger(L, nets[k].channel);
        lua_setfield(L, -2, "channel");
        lua_rawseti(L, -2, k + 1);
    }
    return 1;
}

// wifi.ping([ip], [timeout_ms]) -> ms | nil, err   (the gateway when no ip)
int l_wifiPing(lua_State *L) {
    uint32_t ip = 0;
    if (!lua_isnoneornil(L, 1)) {
        IPAddress a;
        if (!a.fromString(luaL_checkstring(L, 1))) return luaL_argerror(L, 1, "an IPv4 address");
        ip = (uint32_t)a;
    }
    lua_Integer timeout = luaL_optinteger(L, 2, 1000);
    if (timeout < 1 || timeout > wifi_lab::kMaxPingMs) return luaL_argerror(L, 2, "1..2000");
    uint32_t us     = 0;
    const char *err = "";
    bool ok         = wifi_lab::ping(ip, (uint32_t)timeout, us, err);
    lua_host::touch();
    if (!ok) return pushErr(L, err);
    lua_pushnumber(L, us / 1000.0);
    return 1;
}

// wifi.tcp(host, [port]) -> dns_ms, connect_ms | nil, err
int l_wifiTcp(lua_State *L) {
    const char *host  = luaL_checkstring(L, 1);
    lua_Integer port  = luaL_optinteger(L, 2, 443);
    if (port < 1 || port > 65535) return luaL_argerror(L, 2, "1..65535");
    uint32_t dns = 0, tcp = 0;
    const char *err = "";
    bool ok         = wifi_lab::tcpConnect(host, (uint16_t)port, dns, tcp, err);
    lua_host::touch();
    boot_guard::tick();
    if (!ok) return pushErr(L, err);
    lua_pushnumber(L, dns / 1000.0);
    lua_pushnumber(L, tcp / 1000.0);
    return 2;
}

// wifi.download(url, [max_bytes]) -> {status, bytes, head_ms, body_ms} | nil, err
int l_wifiDownload(lua_State *L) {
    const char *url   = luaL_checkstring(L, 1);
    lua_Integer max   = luaL_optinteger(L, 2, 256 * 1024);
    if (max < 1 || max > (lua_Integer)wifi_lab::kMaxDownload) return luaL_argerror(L, 2, "1..1048576");
    if (strncmp(url, "https://", 8) == 0 && lua_host::network() != memory_policy::Network::Https)
        return pushErr(L, "https not declared");
    wifi_lab::Download d;
    const char *err = "";
    bool ok         = wifi_lab::download(url, (uint32_t)max, d, err);
    lua_host::touch();
    boot_guard::tick();
    if (!ok) return pushErr(L, err);
    lua_createtable(L, 0, 4);
    lua_pushinteger(L, d.status);
    lua_setfield(L, -2, "status");
    lua_pushinteger(L, d.bytes);
    lua_setfield(L, -2, "bytes");
    lua_pushinteger(L, d.headMs);
    lua_setfield(L, -2, "head_ms");
    lua_pushinteger(L, d.bodyMs);
    lua_setfield(L, -2, "body_ms");
    return 1;
}

int l_wifiDefault(lua_State *L) {
    espnow_lab::stop();
    bool wasOn = wifi_setup::isOn();
    wifi_lab::restore();
    if (wasOn && needNetwork(L)) wifi_setup::start();  // the app keeps its network
    return 0;
}

// ---------------------------------------------------------------- espnow ---
// Messages straight to other Espressif chips, for apps/espnowlab (ADR 0052).
// cleanup() turns the radio off; the home screen then starts it again.

int rateArg(lua_State *L, int idx) {
    int k = espnow_logic::rateByName(luaL_optstring(L, idx, "1"));
    if (k < 0) luaL_argerror(L, idx, "no such rate");
    return k;
}

// The address at idx, or null for everyone.
const uint8_t *addrArg(lua_State *L, int idx, uint8_t *buf) {
    if (lua_isnoneornil(L, idx)) return nullptr;
    if (!espnow_logic::parseAddr(luaL_checkstring(L, idx), buf)) luaL_argerror(L, idx, "an address, or nil for everyone");
    return buf;
}

// espnow.start(channel) -> true | nil, err
int l_nowStart(lua_State *L) {
    lua_Integer ch  = luaL_checkinteger(L, 1);
    const char *err = "";
    bool ok         = espnow_lab::start((int)ch, err);
    lua_host::touch();  // the radio's start takes a moment
    return pushOk(L, ok, err);
}

int l_nowStop(lua_State *) {
    espnow_lab::stop();
    return 0;
}

// espnow.channel(1..11) -> true | nil, err
int l_nowChannel(lua_State *L) {
    lua_Integer ch  = luaL_checkinteger(L, 1);
    const char *err = "";
    return pushOk(L, espnow_lab::setChannel((int)ch, err), err);
}

// espnow.send(address | nil, data [, rate]) -> us | nil, err
int l_nowSend(lua_State *L) {
    uint8_t buf[espnow_logic::kAddr];
    const uint8_t *to = addrArg(L, 1, buf);
    size_t n;
    const char *data = luaL_checklstring(L, 2, &n);
    if (n < 1 || n > espnow_logic::kMaxData) return luaL_argerror(L, 2, "1 to 1470 bytes");
    int rate        = rateArg(L, 3);
    uint32_t us     = 0;
    const char *err = "";
    if (!espnow_lab::send(to, (const uint8_t *)data, n, rate, us, err)) return pushErr(L, err);
    lua_pushinteger(L, (lua_Integer)(int32_t)us);
    return 1;
}

// espnow.message() -> data, {from, to_all, rssi, noise, rate, channel, us} | nil
int l_nowMessage(lua_State *L) {
    int n = espnow_lab::waiting();
    if (n < 0) return 0;
    luaL_Buffer b;
    uint8_t *data = (uint8_t *)luaL_buffinitsize(L, &b, (size_t)n);
    espnow_logic::Meta m;
    if (!espnow_lab::take(m, data)) return 0;  // only this task takes them, so it is still that one
    luaL_pushresultsize(&b, m.len);
    lua_createtable(L, 0, 7);
    char from[18];
    espnow_logic::formatAddr(m.from, from);
    setStr(L, "from", from);
    lua_pushboolean(L, m.toAll);
    lua_setfield(L, -2, "to_all");
    lua_pushinteger(L, m.rssi);
    lua_setfield(L, -2, "rssi");
    lua_pushinteger(L, m.noise);
    lua_setfield(L, -2, "noise");
    if (m.rate >= 0) setStr(L, "rate", espnow_logic::kRates[m.rate].name);
    lua_pushinteger(L, m.channel);
    lua_setfield(L, -2, "channel");
    lua_pushinteger(L, (lua_Integer)(int32_t)m.us);
    lua_setfield(L, -2, "us");
    return 2;
}

// espnow.burst(address | nil, head, bytes, ms [, rate]) -> true | nil, err
int l_nowBurst(lua_State *L) {
    uint8_t buf[espnow_logic::kAddr];
    const uint8_t *to = addrArg(L, 1, buf);
    size_t headLen;
    const char *head  = luaL_checklstring(L, 2, &headLen);
    lua_Integer bytes = luaL_checkinteger(L, 3), ms = luaL_checkinteger(L, 4);
    if (headLen > (size_t)espnow_lab::kMaxHead) return luaL_argerror(L, 2, "at most 32 bytes");
    if (bytes < (lua_Integer)headLen + 2 || bytes > (lua_Integer)espnow_logic::kMaxData)
        return luaL_argerror(L, 3, "the head and 2 more, up to 1470");
    if (ms < 1 || ms > espnow_lab::kMaxBurstMs) return luaL_argerror(L, 4, "1..3000");
    int rate        = rateArg(L, 5);
    const char *err = "";
    return pushOk(L, espnow_lab::burst(to, (const uint8_t *)head, headLen, (size_t)bytes, (int)ms, rate, err), err);
}

// espnow.status() -> {on, channel, address, version, max, sent, acked, failed,
//                     received, dropped, bursting, burst_sent, burst_acked, burst_us}
int l_nowStatus(lua_State *L) {
    espnow_lab::Status s = espnow_lab::status();
    lua_createtable(L, 0, 14);
    lua_pushboolean(L, s.on);
    lua_setfield(L, -2, "on");
    if (!s.on) return 1;
    lua_pushboolean(L, s.bursting);
    lua_setfield(L, -2, "bursting");
    char addr[18];
    espnow_logic::formatAddr(s.addr, addr);
    setStr(L, "address", addr);
    const struct {
        const char *key;
        uint32_t v;
    } nums[] = {{"channel", (uint32_t)s.channel}, {"version", (uint32_t)s.version},
                {"max", s.version >= 2 ? 1470u : 250u}, {"sent", s.sent}, {"acked", s.acked},
                {"failed", s.failed}, {"received", s.received}, {"dropped", s.dropped},
                {"burst_sent", s.burstSent}, {"burst_acked", s.burstAcked}, {"burst_us", s.burstUs}};
    for (auto &x : nums) {
        lua_pushinteger(L, (lua_Integer)x.v);
        lua_setfield(L, -2, x.key);
    }
    return 1;
}

// ------------------------------------------------------------------- net ---

// Collects a response body, refusing to grow past `max` bytes.
class CappedString : public Stream {
public:
    explicit CappedString(size_t max) : _cap(max) {}
    String body;
    bool overflow = false;
    size_t write(uint8_t b) override { return write(&b, 1); }
    size_t write(const uint8_t *d, size_t n) override {
        if (body.length() + n > _cap) {
            overflow = true;
            return 0;
        }
        body.concat((const char *)d, n);
        return n;
    }
    int available() override { return 0; }
    int read() override { return -1; }
    int peek() override { return -1; }
    void flush() override {}

private:
    size_t _cap;
};

// httpGet's code when http.begin() refused the URL (HTTPClient's own error
// codes are -1 to -11).
constexpr int kBadUrl = -1000;

int l_connected(lua_State *L) {
    lua_pushboolean(L, WiFi.status() == WL_CONNECTED);
    return 1;
}

// net.get(url [, max_bytes]) -> body, status   |   nil, error message
int l_get(lua_State *L) {
    String url = luaL_checkstring(L, 1);
    size_t max = constrain((int)luaL_optinteger(L, 2, 32 * 1024), 1, 64 * 1024);
    bool https = url.startsWith("https://");
    // Room for a TLS connection is only kept back for apps that declared
    // "-- network: https" (memory_policy.h); without it the connection could
    // run out of memory partway through. Fail the same way every time instead.
    if (https && lua_host::network() != memory_policy::Network::Https) {
        lua_pushnil(L);
        lua_pushstring(L, "https not declared");
        return 2;
    }
    if (WiFi.status() != WL_CONNECTED) {
        lua_pushnil(L);
        lua_pushstring(L, "no wi-fi");
        return 2;
    }
    String body;
    bool overflow = false;
    int code      = httpGet(url, max, body, overflow);
    lua_host::touch();
    boot_guard::tick();
    if (code == kBadUrl) {
        lua_pushnil(L);
        lua_pushstring(L, "bad url");
        return 2;
    }
    if (code <= 0) {
        lua_pushnil(L);
        lua_pushstring(L, HTTPClient::errorToString(code).c_str());
        return 2;
    }
    if (overflow) {
        lua_pushnil(L);
        lua_pushfstring(L, "response larger than %d bytes", (int)max);
        return 2;
    }
    lua_pushlstring(L, body.c_str(), body.length());
    lua_pushinteger(L, code);
    return 2;
}

// ---------------------------------------------------------------- crypto ---
// Hashes, AES and signatures, and a key pair of the app's own, for apps that
// talk to other systems (apps/meshcore, ADR 0051). Everything is a string of
// raw bytes. The secret key never reaches Lua.

constexpr size_t kMaxCryptoLen = 4096;

const uint8_t *bytesArg(lua_State *L, int idx, size_t &len) {
    const char *s = luaL_checklstring(L, idx, &len);
    if (len > kMaxCryptoLen) luaL_argerror(L, idx, "at most 4096 bytes");
    return (const uint8_t *)s;
}
const uint8_t *bytesArg(lua_State *L, int idx, size_t want, const char *msg) {
    size_t len;
    const uint8_t *p = bytesArg(L, idx, len);
    if (len != want) luaL_argerror(L, idx, msg);
    return p;
}
int pushBytes(lua_State *L, const uint8_t *p, size_t n) {
    lua_pushlstring(L, (const char *)p, n);
    return 1;
}

// crypto.sha256(data) -> 32 bytes
int l_sha256(lua_State *L) {
    size_t n;
    const uint8_t *p = bytesArg(L, 1, n);
    uint8_t out[crypto_core::kHash];
    crypto_core::sha256(p, n, out);
    return pushBytes(L, out, sizeof(out));
}

// crypto.hmac(key, data) -> 32 bytes | nil, err
int l_hmac(lua_State *L) {
    size_t kn, n;
    const uint8_t *k = bytesArg(L, 1, kn), *p = bytesArg(L, 2, n);
    uint8_t out[crypto_core::kHash];
    if (!crypto_core::hmac(k, kn, p, n, out)) return pushErr(L, "not enough memory");
    return pushBytes(L, out, sizeof(out));
}

// crypto.aes(key, data [, decrypt]) -> as many bytes | nil, err
int l_aes(lua_State *L) {
    const uint8_t *k = bytesArg(L, 1, crypto_core::kAesKey, "a key of 16 bytes");
    size_t n;
    const uint8_t *p = bytesArg(L, 2, n);
    if (n % crypto_core::kAesBlock) return luaL_argerror(L, 2, "a multiple of 16 bytes");
    bool decrypt = lua_toboolean(L, 3);
    luaL_Buffer b;
    uint8_t *out = (uint8_t *)luaL_buffinitsize(L, &b, n);
    bool ok      = crypto_core::aes(k, decrypt, p, n, out);
    luaL_pushresultsize(&b, ok ? n : 0);
    return ok ? 1 : pushErr(L, "aes failed");
}

// crypto.random(count) -> bytes
int l_random(lua_State *L) {
    lua_Integer n = luaL_checkinteger(L, 1);
    if (n < 1 || n > 64) return luaL_argerror(L, 1, "1..64");
    uint8_t out[64];
    esp_fill_random(out, (size_t)n);
    return pushBytes(L, out, (size_t)n);
}

// crypto.identity() -> the app's public key | nil
int l_identity(lua_State *L) {
    uint8_t pub[crypto_core::kPublic];
    if (app_keys::publicKey(lua_host::appFolder().c_str(), pub)) return pushBytes(L, pub, sizeof(pub));
    lua_pushnil(L);
    return 1;
}

// crypto.new_identity() -> the new public key | nil, err
int l_newIdentity(lua_State *L) {
    uint8_t pub[crypto_core::kPublic];
    const char *err = "";
    if (!app_keys::create(lua_host::appFolder().c_str(), pub, err)) return pushErr(L, err);
    return pushBytes(L, pub, sizeof(pub));
}

// crypto.sign(data) -> 64 bytes | nil, err
int l_sign(lua_State *L) {
    size_t n;
    const uint8_t *p = bytesArg(L, 1, n);
    uint8_t sig[crypto_core::kSignature];
    if (!app_keys::sign(lua_host::appFolder().c_str(), p, n, sig)) return pushErr(L, "no identity");
    return pushBytes(L, sig, sizeof(sig));
}

// crypto.verify(public_key, data, signature) -> boolean
int l_verify(lua_State *L) {
    const uint8_t *pub = bytesArg(L, 1, crypto_core::kPublic, "a key of 32 bytes");
    size_t n;
    const uint8_t *p   = bytesArg(L, 2, n);
    const uint8_t *sig = bytesArg(L, 3, crypto_core::kSignature, "a signature of 64 bytes");
    lua_pushboolean(L, crypto_core::verify(pub, p, n, sig));
    return 1;
}

// crypto.shared(public_key) -> 32 bytes | nil, err
int l_shared(lua_State *L) {
    const uint8_t *pub = bytesArg(L, 1, crypto_core::kPublic, "a key of 32 bytes");
    uint8_t out[crypto_core::kShared];
    if (!app_keys::shared(lua_host::appFolder().c_str(), pub, out)) return pushErr(L, "no identity, or a bad key");
    return pushBytes(L, out, sizeof(out));
}

// --------------------------------------------------------------- storage ---
// Files for the app's own data, in /files_sakura/apps/<app>/ (ADR 0014), apart
// from its code in /apps/<app>/, which app sync replaces. Names like
// "notes.txt" or "saves/slot1.txt"; ".." and absolute paths are refused.
// Data that older firmware saved next to the code is not moved or read.
// private.* does the same in a folder that file sync leaves alone (ADR 0051).

String dataDirC(bool priv = false) {
    const String &app = lua_host::appFolder();
    return String(storage::kMount) + (priv ? sakura_files::privateDir(app) : sakura_files::appDir(app));
}

bool fileExists(const String &path) {
    FILE *f = fopen(path.c_str(), "rb");
    if (f) fclose(f);
    return f != nullptr;
}

void makeParent(const String &path) {
    int slash    = path.lastIndexOf('/');
    String sdDir = path.substring(strlen(storage::kMount), slash);  // Arduino SD path
    storage::makeDirs(sdDir.c_str());
}

String dataPath(lua_State *L, int idx, bool priv) {
    String name = luaL_checkstring(L, idx);
    if (name.length() == 0 || name[0] == '/' || name.indexOf("..") >= 0) {
        luaL_argerror(L, idx, "file name must be relative to the app folder");
    }
    return dataDirC(priv) + "/" + name;
}

template <bool priv>
int l_read(lua_State *L) {
    String path = dataPath(L, 1, priv);
    FILE *f     = fopen(path.c_str(), "rb");
    if (!f) {
        lua_pushnil(L);
        return 1;
    }
    luaL_Buffer b;
    luaL_buffinit(L, &b);
    char chunk[512];
    size_t n;
    while ((n = fread(chunk, 1, sizeof(chunk), f)) > 0) luaL_addlstring(&b, chunk, n);
    fclose(f);
    luaL_pushresult(&b);
    return 1;
}

int writeMode(lua_State *L, const char *mode, bool priv) {
    String path = dataPath(L, 1, priv);
    size_t len;
    const char *data = luaL_checklstring(L, 2, &len);
    makeParent(path);
    FILE *f = fopen(path.c_str(), mode);
    bool ok = f && fwrite(data, 1, len, f) == len;
    if (f) ok = (fclose(f) == 0) && ok;
    lua_pushboolean(L, ok);
    return 1;
}

template <bool priv>
int l_write(lua_State *L) { return writeMode(L, "wb", priv); }
template <bool priv>
int l_append(lua_State *L) { return writeMode(L, "ab", priv); }

template <bool priv>
int l_exists(lua_State *L) {
    lua_pushboolean(L, fileExists(dataPath(L, 1, priv)));
    return 1;
}

// ------------------------------------------------------------------- sys ---

int l_millis(lua_State *L) {
    lua_pushinteger(L, (lua_Integer)millis());
    return 1;
}

// Microseconds since power-on, wrapping (32-bit): subtract two readings, as
// the difference stays right across the wrap for up to 35 minutes.
int l_micros(lua_State *L) {
    lua_pushinteger(L, (lua_Integer)(int32_t)(uint32_t)esp_timer_get_time());
    return 1;
}

int l_sleep(lua_State *L) {
    int ms = constrain((int)luaL_checkinteger(L, 1), 0, 1000);
    uint32_t end = millis() + ms;
    while ((int32_t)(millis() - end) < 0) {
        boot_guard::tick();
        delay(min<uint32_t>(10, end - millis()));
    }
    lua_host::touch();
    return 0;
}

int l_exit(lua_State *L) {
    lua_host::requestExit();
    return 0;
}

// The battery task (src/app/battery.cpp) is the only reader of the battery
// ADC, so these use its newest reading. sys.battery() keeps the exact formula
// of M5Unified's getBatteryLevel() for this board, so apps see no change.
int l_battery(lua_State *L) {
    int mv    = battery::lastRawMv();
    int level = (int)((mv - 3300) * 100 / (float)(4150 - 3350));
    lua_pushinteger(L, level < 0 ? 0 : level > 100 ? 100 : level);
    return 1;
}

// Raw battery voltage in millivolts (one ADC reading, not averaged).
int l_batteryMv(lua_State *L) {
    lua_pushinteger(L, battery::lastRawMv());
    return 1;
}

// "2026-11-29T01:01:00Z", or nil if the clock was not set.
int l_utc(lua_State *L) {
    time_t t = time(nullptr);
    if (t < 1700000000) {
        lua_pushnil(L);
        return 1;
    }
    struct tm tm;
    gmtime_r(&t, &tm);
    char buf[24];
    strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tm);
    lua_pushstring(L, buf);
    return 1;
}

// sys.heap() -> free, largest: the internal heap the firmware and Lua share
// (not just this app's part). Compared with sys.memory() it shows what Lua's
// allocations really cost (block headers, alignment). For apps/memtest.
int l_heap(lua_State *L) {
    lua_pushinteger(L, (lua_Integer)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
    lua_pushinteger(L, (lua_Integer)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL));
    return 2;
}

// Chip temperature in degrees C (the ESP32-S3's own sensor; rough).
int l_temp(lua_State *L) {
    lua_pushnumber(L, temperatureRead());
    return 1;
}

int l_memory(lua_State *L) {
    lua_pushinteger(L, (lua_Integer)lua_host::memoryUsed());
    lua_pushinteger(L, (lua_Integer)lua_host::memoryLimit());
    return 2;
}

// -------------------------------------------------------------------- os ---

int l_osClock(lua_State *L) {
    lua_pushnumber(L, millis() / 1000.0f);
    return 1;
}

int l_osTime(lua_State *L) {
    lua_pushinteger(L, (lua_Integer)time(nullptr));
    return 1;
}

// ---------------------------------------------------------------- tables ---

void newLib(lua_State *L, const char *name, const luaL_Reg *fns) {
    lua_newtable(L);
    luaL_setfuncs(L, fns, 0);
    lua_setglobal(L, name);
}

void setIntField(lua_State *L, const char *table, const char *key, lua_Integer v) {
    lua_getglobal(L, table);
    lua_pushinteger(L, v);
    lua_setfield(L, -2, key);
    lua_pop(L, 1);
}

void setStrField(lua_State *L, const char *table, const char *key, const char *v) {
    lua_getglobal(L, table);
    lua_pushstring(L, v);
    lua_setfield(L, -2, key);
    lua_pop(L, 1);
}

}  // namespace

int httpGet(const String &url, size_t max, String &body, bool &overflow) {
    bool https = url.startsWith("https://");
    NetworkClientSecure secure;
    NetworkClient plain;
    HTTPClient http;
    secure.useBuiltinCACertBundle();
    http.setFollowRedirects(HTTPC_STRICT_FOLLOW_REDIRECTS);
    http.setTimeout(10000);
    http.setUserAgent(String("cardputer-fw/") + FW_VERSION);
    if (!(https ? http.begin(secure, url) : http.begin(plain, url))) return kBadUrl;
    int code = http.GET();
    CappedString out(max);
    if (code > 0) http.writeToStream(&out);
    http.end();
    overflow = out.overflow;
    body     = std::move(out.body);
    return code;
}

void registerAll(lua_State *L) {
    s_brightness = screen_off::brightness();
    static const luaL_Reg screen[] = {
        {"clear", l_clear},   {"text", l_text},     {"text_width", l_textWidth},
        {"rect", l_rect},     {"circle", l_circle}, {"line", l_line},
        {"pixel", l_pixel},   {"rgb", l_rgb},       {"width", l_width},
        {"height", l_height}, {"buffered", l_buffered}, {"show", l_show}, {"direct", l_direct},
        {"overdrawn", l_overdrawn},
        {"brightness", l_brightness}, {"off_keys", l_offKeys}, {nullptr, nullptr},
    };
    newLib(L, "screen", screen);
    struct { const char *n; uint16_t c; } colors[] = {
        {"BLACK", TFT_BLACK},   {"WHITE", TFT_WHITE},     {"RED", TFT_RED},
        {"GREEN", TFT_GREEN},   {"BLUE", TFT_BLUE},       {"YELLOW", TFT_YELLOW},
        {"CYAN", TFT_CYAN},     {"MAGENTA", TFT_MAGENTA}, {"ORANGE", TFT_ORANGE},
        {"GREY", TFT_LIGHTGREY}, {"DARKGREY", TFT_DARKGREY}, {"NAVY", TFT_NAVY},
    };
    for (auto &c : colors) setIntField(L, "screen", c.n, c.c);

    static const luaL_Reg keys[] = {{"down", l_keyDown}, {nullptr, nullptr}};
    newLib(L, "keys", keys);

    static const luaL_Reg sound[] = {
        {"tone", l_tone}, {"volume", l_volume}, {"stop", l_stop}, {nullptr, nullptr}};
    newLib(L, "sound", sound);

    s_ledUsed = false;
    static const luaL_Reg led[] = {
        {"set", l_ledSet}, {"brightness", l_ledBrightness}, {"timing", l_ledTiming}, {nullptr, nullptr}};
    newLib(L, "led", led);

    static const luaL_Reg backlight[] = {
        {"pwm", l_blPwm},   {"fade", l_blFade},       {"gpio", l_blGpio},
        {"info", l_blInfo}, {"default", l_blDefault}, {nullptr, nullptr}};
    newLib(L, "backlight", backlight);

    static const luaL_Reg lcd[] = {
        {"sleep", l_lcdSleep},       {"display", l_lcdDisplay},         {"idle", l_lcdIdle},
        {"invert", l_lcdInvert},     {"color_depth", l_lcdColorDepth},  {"gamma", l_lcdGamma},
        {"partial", l_lcdPartial},   {"frame_rate", l_lcdFrameRate},    {"porch", l_lcdPorch},
        {"spi_clock", l_lcdSpiClock}, {"status", l_lcdStatus},          {"refresh_hz", l_lcdRefreshHz},
        {"reset", l_lcdReset},       {nullptr, nullptr}};
    newLib(L, "lcd", lcd);

    static const luaL_Reg cpu[] = {
        {"freq", l_cpuFreq}, {"info", l_cpuInfo}, {"light_sleep", l_cpuLightSleep},
        {"default", l_cpuDefault}, {nullptr, nullptr}};
    newLib(L, "cpu", cpu);

    static const luaL_Reg imu[] = {
        {"accel", l_imuAccel},   {"gyro", l_imuGyro}, {"power", l_imuPower}, {"feature", l_imuFeature},
        {"read", l_imuRead},     {"temp", l_imuTemp}, {"events", l_imuEvents}, {"info", l_imuInfo},
        {"reset", l_imuReset},   {nullptr, nullptr}};
    newLib(L, "imu", imu);

    static const luaL_Reg lora[] = {
        {"start", l_loraStart},     {"stop", l_loraStop},       {"set", l_loraSet},
        {"receive", l_loraReceive}, {"standby", l_loraStandby}, {"rssi", l_loraRssi},
        {"sweep", l_loraSweep},     {"packet", l_loraPacket},   {"airtime", l_loraAirtime},
        {"arm", l_loraArm},         {"send", l_loraSend},       {"status", l_loraStatus},
        {"info", l_loraInfo},       {"registers", l_loraRegisters}, {nullptr, nullptr}};
    newLib(L, "lora", lora);

    static const luaL_Reg gps[] = {
        {"start", l_gpsStart}, {"stop", l_gpsStop},       {"set", l_gpsSet},   {"settings", l_gpsSettings},
        {"fix", l_gpsFix},     {"restart", l_gpsRestart}, {"sats", l_gpsSats}, {"line", l_gpsLine},
        {"status", l_gpsStatus}, {"info", l_gpsInfo},     {"assist", l_gpsAssist}, {nullptr, nullptr}};
    newLib(L, "gps", gps);

    static const luaL_Reg mic[] = {
        {"start", l_micStart},       {"stop", l_micStop},           {"pause", l_micPause}, {"set", l_micSet},
        {"settings", l_micSettings}, {"status", l_micStatus},       {"level", l_micLevel}, {"wave", l_micWave},
        {"spectrum", l_micSpectrum}, {"tone", l_micTone},           {"registers", l_micRegisters},
        {"record", l_micRecord},     {"clips", l_micClips},         {"envelope", l_micEnvelope},
        {"play", l_micPlay},         {"erase", l_micErase},         {"erase_all", l_micEraseAll},
        {nullptr, nullptr}};
    newLib(L, "mic", mic);

    static const luaL_Reg wifi[] = {
        {"radio", l_wifiRadio},       {"tx_power", l_wifiTxPower},   {"power_save", l_wifiPowerSave},
        {"protocol", l_wifiProtocol}, {"bandwidth", l_wifiBandwidth}, {"listen_interval", l_wifiListen},
        {"reconnect", l_wifiReconnect}, {"info", l_wifiInfo},        {"scan", l_wifiScan},
        {"scan_result", l_wifiScanResult}, {"ping", l_wifiPing},     {"tcp", l_wifiTcp},
        {"download", l_wifiDownload}, {"default", l_wifiDefault},    {nullptr, nullptr}};
    newLib(L, "wifi", wifi);
    wifi_lab::resetStats();  // link counters count from this app's start

    static const luaL_Reg espnow[] = {
        {"start", l_nowStart},     {"stop", l_nowStop},   {"channel", l_nowChannel}, {"send", l_nowSend},
        {"message", l_nowMessage}, {"burst", l_nowBurst}, {"status", l_nowStatus},   {nullptr, nullptr}};
    newLib(L, "espnow", espnow);

    static const luaL_Reg net[] = {{"connected", l_connected}, {"get", l_get}, {nullptr, nullptr}};
    newLib(L, "net", net);

    static const luaL_Reg store[] = {
        {"read", l_read<false>}, {"write", l_write<false>}, {"append", l_append<false>}, {"exists", l_exists<false>},
        {nullptr, nullptr}};
    newLib(L, "storage", store);
    static const luaL_Reg priv[] = {
        {"read", l_read<true>}, {"write", l_write<true>}, {"append", l_append<true>}, {"exists", l_exists<true>},
        {nullptr, nullptr}};
    newLib(L, "private", priv);

    static const luaL_Reg crypto[] = {
        {"sha256", l_sha256}, {"hmac", l_hmac},   {"aes", l_aes},       {"random", l_random},
        {"sign", l_sign},     {"verify", l_verify}, {"shared", l_shared}, {"identity", l_identity},
        {"new_identity", l_newIdentity}, {nullptr, nullptr}};
    newLib(L, "crypto", crypto);

    static const luaL_Reg sys[] = {
        {"millis", l_millis}, {"micros", l_micros}, {"sleep", l_sleep},   {"exit", l_exit},
        {"battery", l_battery}, {"battery_mv", l_batteryMv}, {"memory", l_memory},
        {"heap", l_heap}, {"temp", l_temp},
        {"utc", l_utc}, {nullptr, nullptr}};
    newLib(L, "sys", sys);
    setIntField(L, "sys", "version", FW_VERSION);
    setStrField(L, "sys", "version_name", FW_VERSION_NAME);
    {
        String v = app_sync::appVersion(lua_host::appFolder());
        setStrField(L, "sys", "app_version", v.length() ? v.c_str() : "0.0.0");
    }
    setStrField(L, "sys", "app", lua_host::appFolder().c_str());
    setStrField(L, "sys", "app_dir", lua_host::appDir().c_str());
    setStrField(L, "sys", "data_dir", dataDirC().c_str());
    setStrField(L, "sys", "private_dir", dataDirC(true).c_str());
    setIntField(L, "sys", "boot", sakura_files::bootNumber());

    static const luaL_Reg os[] = {{"clock", l_osClock}, {"time", l_osTime}, {nullptr, nullptr}};
    newLib(L, "os", os);
}

void tick() {
    if (s_ledLog.due(millis())) events::log("led_off");
    backlight_lab::tick();  // settled low-level changes (ADR 0032)
    panel_lab::tick();
    cpu_lab::tick();  // ADR 0033
    imu_lab::tick();  // ADR 0035
    lora_lab::tick();  // ADR 0036: takes in packets, ends a transmission
    gps_lab::tick();   // ADR 0039: takes in what the receiver sent
    mic_lab::tick();   // ADR 0042: takes in samples, feeds the speaker
    wifi_lab::tick();  // ADR 0034
    espnow_lab::tick();  // ADR 0052
}

bool repaint() {
    if (!s_canvas || s_direct) {  // drawn straight to the screen: only the app can redraw it
        s_overdrawn = true;
        return false;
    }
    s_canvas->pushSprite(0, 0);
    return true;
}

void cleanup() {
    // The CPU clock first (ADR 0033): below 80 MHz the bus clock is slow too,
    // and everything after this, and the updater after the app, expects 240.
    cpu_lab::restore();
    // ESP-NOW (ADR 0052): off, and the radio with it. net_policy::afterApp()
    // starts it again if the home screen wants it.
    espnow_lab::restore();
    // The app's Wi-Fi settings (ADR 0034): the radio goes off if it changed
    // any, and net_policy::afterApp() starts it again with the firmware's.
    wifi_lab::restore();
    // The motion sensor (ADR 0035): set up again as at boot if the app changed
    // anything, so a setting never outlives the app.
    imu_lab::restore();
    // The LoRa radio (ADR 0036): asleep, nothing sent any more, off the SD
    // card's bus.
    lora_lab::restore();
    // The GPS receiver (ADR 0039): its settings as they were, the line closed.
    gps_lab::restore();
    // The microphone (ADR 0042): off, a recording saved, the codec's settings
    // as they were.
    mic_lab::restore();
    s_direct = s_overdrawn = false;
    if (s_canvas) {
        s_canvas->deleteSprite();
        delete s_canvas;
        s_canvas = nullptr;
    }
    M5Cardputer.Speaker.stop();
    if (s_ledUsed) {  // off, and back to the default for the next app
        led_lab::restore();  // the usual bit times first, or it may not understand "off"
        M5.Led.setAllColor(0, 0, 0);
        M5.Led.setBrightness(kLedBrightness);
        if (s_ledLog.flush()) events::log("led_off");  // turned off as the app exits
        s_ledUsed = false;
    }
    // Low-level backlight and panel settings (ADR 0032): the panel is reset if
    // the app changed it, and the backlight pin goes back to M5GFX.
    panel_lab::restore();
    backlight_lab::restore();
    screen_off::setBrightness(s_brightness);
    screen_off::clearAllowedKeys();
}

}  // namespace api
