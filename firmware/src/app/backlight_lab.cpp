#include "backlight_lab.h"

#include <M5Cardputer.h>
#include <driver/ledc.h>
#include <esp32-hal-periman.h>

#include "events.h"
#include "screen_off.h"
#include "settle_log.h"

namespace backlight_lab {

namespace {

constexpr uint8_t kPin          = 38;        // backlight PWM and LED power (ADR 0023)
constexpr uint64_t kLedcClockHz = 80000000;  // freq x 2^bits can't go above this
constexpr uint32_t kMaxFadeMs   = 30000;

Mode s_mode       = Mode::Default;
uint32_t s_freq   = 0;  // as asked; the timer may round it
uint8_t s_bits    = 0;
uint32_t s_duty   = 0;  // the app's duty (a fade's target once it starts)
uint32_t s_hpoint = 0;
uint32_t s_fadeEnd    = 0;  // millis() when the running fade ends; 0 = none
bool s_fadeInstalled  = false;
bool s_suspended      = false;  // screen off (G0): dark until resume()
bool s_logStarted     = false;
settle_log::SettleLog s_log;

// The LEDC channel Arduino gave the pin (ledcAttach picks it).
bool channel(ledc_mode_t &group, ledc_channel_t &ch) {
    auto *h = (ledc_channel_handle_t *)perimanGetPinBus(kPin, ESP32_BUS_TYPE_LEDC);
    if (!h) return false;
    group = (ledc_mode_t)(h->channel / SOC_LEDC_CHANNEL_NUM);
    ch    = (ledc_channel_t)(h->channel % SOC_LEDC_CHANNEL_NUM);
    return true;
}

uint8_t attachedBits() {
    auto *h = (ledc_channel_handle_t *)perimanGetPinBus(kPin, ESP32_BUS_TYPE_LEDC);
    return h ? h->channel_resolution : 0;
}

bool fading() { return s_fadeEnd && (int32_t)(millis() - s_fadeEnd) < 0; }

// Ends a fade where it is: s_duty becomes the duty it stopped at, so anything
// that rewrites s_duty later (a refused change rolling back, resume) doesn't
// jump to a target the fade never reached.
//
// Always asks the driver, even when s_fadeEnd says the fade is over: the
// hardware fade can run a little past the time asked (its steps round), and
// detaching the channel with a fade still running frees the fade service
// under its interrupt. ledc_fade_stop() on a finished fade just returns.
void stopFade() {
    if (!s_fadeEnd) return;
    ledc_mode_t g;
    ledc_channel_t c;
    if (s_fadeInstalled && channel(g, c)) {
        ledc_fade_stop(g, c);  // waits for the fade to really stop
        s_duty = ledc_get_duty(g, c);
    }
    s_fadeEnd = 0;
}

// Arduino uninstalls the LEDC fade service when the last channel is
// detached, so after any detach it must be installed again before a fade.
void detach() {
    ledcDetach(kPin);
    s_fadeInstalled = false;
}

// The duty the LEDC outputs now (moves during a fade).
uint32_t currentDuty() {
    ledc_mode_t g;
    ledc_channel_t c;
    return channel(g, c) ? ledc_get_duty(g, c) : s_duty;
}

// The IDF call, not ledcWrite(): it takes the phase too, and 2^bits as
// "always on" without Arduino's adjustment.
void writeDuty(uint32_t duty, uint32_t hpoint) {
    ledc_mode_t g;
    ledc_channel_t c;
    if (!channel(g, c)) return;
    ledc_set_duty_with_hpoint(g, c, duty, hpoint);
    ledc_update_duty(g, c);
}

// The pin back to M5GFX's own PWM (256 Hz, 9 bits), lit at the level the
// rest of the firmware set, or dark while the screen is off.
void defaultPin() {
    detach();
    if (auto *light = M5.Display.light()) light->init(screen_off::isOff() ? 0 : M5.Display.getBrightness());
}

void describe(char *d, size_t n) {
    switch (s_mode) {
    case Mode::Default: snprintf(d, n, "default"); break;
    case Mode::High: snprintf(d, n, "high"); break;
    case Mode::Low: snprintf(d, n, "low"); break;
    case Mode::Pwm:
        // Mid-fade (a row flushed by restore()), the duty it had reached.
        snprintf(d, n, "pwm %luHz %ub %lu/%lu h%lu", (unsigned long)ledcReadFreq(kPin), (unsigned)s_bits,
                 (unsigned long)(fading() ? currentDuty() : s_duty), (unsigned long)(1ul << s_bits),
                 (unsigned long)s_hpoint);
        break;
    }
}

void noteChange() {
    if (!s_logStarted) {
        s_log.baseline("default");
        s_logStarted = true;
    }
    s_log.changed(millis());
}

}  // namespace

bool setPwm(uint32_t freq, uint8_t bits, uint32_t duty, uint32_t hpoint, uint32_t &actual,
            const char *&err) {
    if (bits < 1 || bits > 14) {
        err = "bits must be 1..14";
        return false;
    }
    if (freq < 1 || ((uint64_t)freq << bits) > kLedcClockHz) {
        err = "freq x 2^bits over 80 MHz";
        return false;
    }
    uint32_t full = 1ul << bits;
    if (duty > full) duty = full;
    if (hpoint >= full) hpoint = full - 1;
    stopFade();
    if (s_mode != Mode::Pwm || freq != s_freq || bits != s_bits) {
        detach();  // M5GFX's channel, ours, or nothing (plain GPIO)
        if (!ledcAttach(kPin, freq, bits)) {
            err = "LEDC can't make this frequency";
            // Put back what was there.
            if (s_mode == Mode::Pwm && ledcAttach(kPin, s_freq, s_bits)) {
                writeDuty(s_suspended ? 0 : s_duty, s_hpoint);
            } else if (s_mode == Mode::High || s_mode == Mode::Low) {
                pinMode(kPin, OUTPUT);
                digitalWrite(kPin, s_mode == Mode::High && !s_suspended ? HIGH : LOW);
            } else {
                s_mode = Mode::Default;
                defaultPin();
            }
            return false;
        }
    }
    s_mode   = Mode::Pwm;
    s_freq   = freq;
    s_bits   = bits;
    s_duty   = duty;
    s_hpoint = hpoint;
    writeDuty(s_suspended ? 0 : duty, hpoint);
    actual = ledcReadFreq(kPin);
    noteChange();
    return true;
}

bool fade(uint32_t target, uint32_t ms, const char *&err) {
    if (s_mode != Mode::Pwm) {
        err = "fade needs PWM mode";
        return false;
    }
    if (target > (1ul << s_bits)) target = 1ul << s_bits;
    if (ms > kMaxFadeMs) ms = kMaxFadeMs;
    stopFade();
    if (s_suspended || ms == 0) {
        s_duty = target;
        if (!s_suspended) writeDuty(target, s_hpoint);
        noteChange();
        return true;
    }
    ledc_mode_t g;
    ledc_channel_t c;
    if (!channel(g, c)) {
        err = "no LEDC channel";
        return false;
    }
    if (!s_fadeInstalled) {
        esp_err_t e     = ledc_fade_func_install(0);
        s_fadeInstalled = e == ESP_OK || e == ESP_ERR_INVALID_STATE;  // already installed
    }
    if (!s_fadeInstalled || ledc_set_fade_with_time(g, c, target, ms) != ESP_OK ||
        ledc_fade_start(g, c, LEDC_FADE_NO_WAIT) != ESP_OK) {
        err = "LEDC refused the fade";
        return false;
    }
    s_fadeEnd = millis() + ms;
    if (!s_fadeEnd) s_fadeEnd = 1;
    s_duty = target;  // where it ends
    noteChange();
    return true;
}

void setGpio(bool high) {
    stopFade();
    detach();
    pinMode(kPin, OUTPUT);
    digitalWrite(kPin, high && !s_suspended ? HIGH : LOW);
    s_mode = high ? Mode::High : Mode::Low;
    noteChange();
}

Info info() {
    Info i{s_mode, 0, 0, 0, 0, false};
    ledc_mode_t g;
    ledc_channel_t c;
    switch (s_mode) {
    case Mode::Default:  // M5GFX's own PWM
    case Mode::Pwm:
        i.freq = ledcReadFreq(kPin);
        i.bits = s_mode == Mode::Pwm ? s_bits : attachedBits();
        if (channel(g, c)) {
            i.duty   = ledc_get_duty(g, c);
            i.hpoint = (uint32_t)ledc_get_hpoint(g, c);
        }
        i.fading = fading();
        break;
    case Mode::High: i.duty = s_suspended ? 0 : 1; break;
    case Mode::Low: break;
    }
    return i;
}

bool active() { return s_mode != Mode::Default; }

void restore() {
    if (s_mode == Mode::Default) return;
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.flush(d)) events::log("backlight_lab", d);  // a change still settling
    stopFade();
    s_mode = Mode::Default;
    defaultPin();  // detaching the last channel uninstalls the fade service (Arduino)
    s_log.changed(millis());
    if (s_log.flush("default")) events::log("backlight_lab", "default");
}

void releaseForInit() {
    restore();
    detach();
}

void suspend() {
    if (s_suspended) return;
    // Also in Default mode (M5GFX's pin, left alone): a backlight.* call
    // while the screen is off must not light it.
    s_suspended = true;
    if (s_mode == Mode::Default) return;
    stopFade();  // first: M5GFX's duty write would wait for a running fade
    if (s_mode == Mode::Pwm) writeDuty(0, s_hpoint);
    else digitalWrite(kPin, LOW);
}

void resume() {
    if (!s_suspended) return;
    s_suspended = false;
    if (s_mode == Mode::Pwm) writeDuty(s_duty, s_hpoint);
    else if (s_mode == Mode::High) digitalWrite(kPin, HIGH);
}

uint8_t litLevel() {
    if (s_suspended) return 0;
    switch (s_mode) {
    case Mode::High: return 255;
    case Mode::Low: return 0;
    case Mode::Pwm: {
        ledc_mode_t g;
        ledc_channel_t c;
        if (!channel(g, c)) return 0;
        uint32_t level = (uint32_t)(((uint64_t)ledc_get_duty(g, c) * 255) >> s_bits);
        return level > 255 ? 255 : (uint8_t)level;
    }
    default: return 0;
    }
}

void tick() {
    // A running fade is logged once it ends, with the duty it reached.
    if (!s_log.pending() || fading()) return;
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.due(millis(), d)) events::log("backlight_lab", d);
}

}  // namespace backlight_lab
