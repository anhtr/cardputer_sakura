#include "panel_lab.h"

#include <M5Cardputer.h>

#include "backlight_lab.h"
#include "events.h"
#include "screen_off.h"
#include "settle_log.h"

namespace panel_lab {

namespace {

// ST7789 commands (datasheet section 9).
constexpr uint8_t kDispOff = 0x28, kDispOn = 0x29;
constexpr uint8_t kPtlon = 0x12, kNoron = 0x13, kPtlar = 0x30;
constexpr uint8_t kGamset = 0x26, kRddst = 0x09, kGscan = 0x45;
constexpr uint8_t kPorctrl = 0xB2, kFrctrl2 = 0xC6;

constexpr uint32_t kSleepGapMs  = 120;       // between SLPIN and SLPOUT, either way
constexpr uint32_t kApbHz       = 80000000;  // the SPI clock is 80 MHz / n
// Partial mode lights panel rows 100..219: the middle half of the visible
// rows 40..279 (M5GFX's offset). In landscape that is a band of columns.
constexpr uint16_t kPartialStart = 100, kPartialEnd = 219;

bool s_changed      = false;  // anything to undo
uint32_t s_lastSleep = 0;     // millis() of the last sleep command (init's too)
uint32_t s_spiDefault = 0;    // the clock M5GFX set up (40 MHz), read on first change
int s_rate = 15, s_porchBack = 12, s_porchFront = 12;
settle_log::SettleLog s_timingLog;
bool s_timingStarted = false;

void command(uint8_t cmd, const uint8_t *data = nullptr, size_t n = 0) {
    auto &d = M5.Display;
    d.startWrite();
    d.writeCommand(cmd);
    for (size_t i = 0; i < n; i++) d.writeData(data[i]);
    d.endWrite();
}

void logPanel(const char *what, bool on) {
    char d[24];
    snprintf(d, sizeof(d), "%s %s", what, on ? "on" : "off");
    events::log("panel", d);
}

lgfx::IBus *bus() { return M5.Display.getPanel()->getBus(); }

void describeTiming(char *d, size_t n) {
    snprintf(d, n, "rate %d porch %d/%d spi %lu", s_rate, s_porchBack, s_porchFront,
             (unsigned long)bus()->getClock());
}

void timingChanged() {
    if (!s_timingStarted) {
        char d[settle_log::kTextMax];
        describeTiming(d, sizeof(d));  // before the change: still the defaults
        s_timingLog.baseline(d);
        s_timingStarted = true;
    }
    s_changed = true;
}

void waitSleepGap() {
    uint32_t since = millis() - s_lastSleep;
    if (since < kSleepGapMs) delay(kSleepGapMs - since);
}

}  // namespace

void sleep(bool on) {
    waitSleepGap();
    M5.Display.getPanel()->setSleep(on);
    s_lastSleep = millis();
    delay(5);  // the panel takes no command for 5 ms after either
    s_changed = true;
    logPanel("sleep", on);
}

void display(bool on) {
    command(on ? kDispOn : kDispOff);
    s_changed = true;
    logPanel("display", on);
}

void idle(bool on) {
    M5.Display.getPanel()->setPowerSave(on);  // M5GFX's name for IDMON/IDMOFF
    s_changed = true;
    logPanel("idle", on);
}

void invert(bool on) {
    M5.Display.invertDisplay(on);
    s_changed = true;
    logPanel("invert", on);
}

void colorDepth(int bits) {
    M5.Display.setColorDepth(bits == 18 ? lgfx::rgb666_3Byte : lgfx::rgb565_2Byte);
    s_changed = true;
    events::log("panel", bits == 18 ? "color 18" : "color 16");
}

void gamma(int curve) {
    curve       = constrain(curve, 1, 4);
    uint8_t arg = 1 << (curve - 1);
    command(kGamset, &arg, 1);
    s_changed = true;
    char d[12];
    snprintf(d, sizeof(d), "gamma %d", curve);
    events::log("panel", d);
}

void partial(bool on) {
    if (on) {
        const uint8_t area[] = {kPartialStart >> 8, kPartialStart & 0xFF, kPartialEnd >> 8, kPartialEnd & 0xFF};
        command(kPtlar, area, sizeof(area));
        command(kPtlon);
    } else {
        command(kNoron);
    }
    s_changed = true;
    logPanel("partial", on);
}

void frameRate(int rtna) {
    timingChanged();
    s_rate      = constrain(rtna, 0, 31);
    uint8_t arg = (uint8_t)s_rate;  // NLA (top 3 bits) stays 0, as at power-on
    command(kFrctrl2, &arg, 1);
    s_timingLog.changed(millis());
}

void porch(int back, int front) {
    timingChanged();
    back = constrain(back, 1, 127), front = constrain(front, 1, 127);
    s_porchBack = back, s_porchFront = front;
    // Idle and partial porches keep their power-on value (0x33).
    const uint8_t args[] = {(uint8_t)back, (uint8_t)front, 0x00, 0x33, 0x33};
    command(kPorctrl, args, sizeof(args));
    s_timingLog.changed(millis());
}

uint32_t spiClock(uint32_t hz) {
    timingChanged();
    if (!s_spiDefault) s_spiDefault = bus()->getClock();
    hz          = constrain(hz, 1u, kApbHz);
    uint32_t n  = (kApbHz + hz - 1) / hz;  // the divider rounds the clock down
    uint32_t at = kApbHz / n;
    bus()->setClock(at);
    s_timingLog.changed(millis());
    return at;
}

uint32_t status() {
    // readCommand() puts the first byte in the low bits; the datasheet's D31
    // is the first byte's top bit.
    uint32_t r = M5.Display.getPanel()->readCommand(kRddst, 0, 4);
    return (r & 0xFF) << 24 | (r & 0xFF00) << 8 | (r >> 8 & 0xFF00) | r >> 24;
}

float refreshHz() {
    auto *p      = M5.Display.getPanel();
    auto scan    = [p]() {
        uint32_t r = p->readCommand(kGscan, 0, 2);
        return (int)(((r & 0xFF) << 8 | (r >> 8 & 0xFF)) & 0x3FF);
    };
    uint32_t t0 = micros(), first = 0, last = 0;
    int prev = scan(), wraps = 0;
    while (micros() - t0 < 100000) {
        int s = scan();
        if (s < prev - 50) {  // back to the top: a new frame started
            uint32_t t = micros();
            if (!wraps) first = t;
            last = t;
            wraps++;
        }
        prev = s;
    }
    if (wraps < 2 || last == first) return 0;
    return (wraps - 1) * 1e6f / (float)(last - first);
}

void reset() {
    char d[settle_log::kTextMax];
    describeTiming(d, sizeof(d));
    if (s_timingLog.flush(d)) events::log("panel_timing", d);  // a change still settling
    // The backlight goes back to M5GFX, and its LEDC channel is let go: the
    // panel's init sets the backlight up again and can't attach a pin that is
    // still attached (it would leave the screen dark).
    backlight_lab::releaseForInit();
    auto &disp = M5.Display;
    auto *p    = disp.getPanel();
    if (s_spiDefault) bus()->setClock(s_spiDefault);
    waitSleepGap();
    p->init(true);  // RST (G33) low, then M5GFX's init commands, ending awake
    s_lastSleep = millis();
    disp.startWrite();
    disp.invertDisplay(false);
    disp.setColorDepth(lgfx::rgb565_2Byte);
    disp.setRotation(disp.getRotation());
    disp.endWrite();
    if (screen_off::isOff()) {
        waitSleepGap();
        p->setSleep(true);  // init left it awake and dark (light init(0)); keep it off
        s_lastSleep = millis();
    } else {
        disp.setBrightness(disp.getBrightness());
    }
    s_rate = 15, s_porchBack = 12, s_porchFront = 12;
    s_changed = false;
    describeTiming(d, sizeof(d));
    s_timingLog.baseline(d);
    events::log("panel", "reset");
}

void restore() {
    if (s_changed) reset();
}

void tick() {
    if (!s_timingLog.pending()) return;
    char d[settle_log::kTextMax];
    describeTiming(d, sizeof(d));
    if (s_timingLog.due(millis(), d)) events::log("panel_timing", d);
}

}  // namespace panel_lab
