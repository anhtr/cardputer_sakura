#include "low_battery.h"

#include <M5Cardputer.h>
#include <driver/gpio.h>
#include <esp_sleep.h>

#include "../runtime/api.h"
#include "../system/boot_guard.h"
#include "../system/ui.h"
#include "../system/wifi_setup.h"
#include "battery.h"
#include "events.h"
#include "lora_lab.h"
#include "low_battery_logic.h"
#include "mic_lab.h"
#include "screen_off.h"

namespace low_battery {

namespace {

constexpr gpio_num_t kBacklightPin = GPIO_NUM_38;  // backlight PWM (and the LED's power)
constexpr uint32_t kCheckMs        = 1000;
constexpr int kOffCountdownS       = 10;

Logic s_logic;
uint32_t s_lastMs = 0;
bool s_busy       = false;  // showing a screen: pollKey() calls tick() again
bool s_warned     = false;  // the warning was shown since the level was last Ok
bool s_redraw     = false;

String volts(float mv) { return String(mv / 1000.0f, 2) + " V"; }

void logEvent(const char *name, float mv) {
    char d[16];
    snprintf(d, sizeof(d), "%d mV", (int)mv);
    events::log(name, d);
}

void warn(float mv) {
    logEvent("battery_low", mv);
    screen_off::leaveForMessage();  // wake the screen: this must be seen
    ui::screen("Battery low");
    ui::line(0, "Battery at " + volts(mv) + ".", TFT_RED);
    ui::line(1, "Plug in soon. The device turns", TFT_YELLOW);
    ui::line(2, "itself off at " + volts(kOffMv) + ".", TFT_YELLOW);
    ui::footer("Any key to continue");
    ui::waitForKey(8000);
    s_redraw = true;   // the home screen redraws itself
    api::repaint();    // an app with screen.buffered(true): put its frame back
}

[[noreturn]] void powerOff(float mv) {
    logEvent("power_off", mv);
    screen_off::leaveForMessage();
    ui::screen("Battery empty");
    ui::line(0, "Turning off to protect", TFT_RED);
    ui::line(1, "the battery (" + volts(mv) + ").", TFT_RED);
    ui::line(3, "Charge it, then switch the");
    ui::line(4, "power off and on.");
    for (int s = kOffCountdownS; s > 0; s--) {
        ui::footer("Off in " + String(s) + " s");
        boot_guard::tick();
        delay(1000);
    }
    wifi_setup::off();
    lora_lab::restore();  // an app may have left the radio receiving (ADR 0036)
    mic_lab::restore();   // ends and saves a recording (ADR 0042)
    M5.Led.setAllColor(0, 0, 0);
    screen_off::enter();  // backlight 0, panel asleep; the device log sees it dark
    // Deep sleep clears RAM: write the device log's partial minute and the
    // queued events (power_off) first, and only sleep once no SD card write
    // is in progress.
    if (!battery::writeNow(2000)) delay(300);
    // Keep the backlight pin low while asleep (it would float otherwise).
    gpio_hold_en(kBacklightPin);
    gpio_deep_sleep_hold_en();
    // No wake-up source: only the power switch (or reset) starts it again,
    // and that goes through the launcher as at any power-on.
    esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_ALL);
    esp_deep_sleep_start();
}

}  // namespace

bool tick() {
    if (s_busy || !battery::running()) return false;
    uint32_t now = millis();
    if (now - s_lastMs < kCheckMs) return false;
    s_lastMs = now;
    battery::State st = battery::state();
    Level level       = s_logic.update(now, st.mv, st.charging, st.noBatt);
    if (level == Level::Ok) {
        s_warned = false;
        return false;
    }
    s_busy = true;
    // A fresh build proves itself in its first 20 s; turning off then would
    // look like a crash to the boot guard and roll it back.
    if (level == Level::Off && !boot_guard::isPendingVerify()) powerOff(st.mv);
    bool shown = false;
    if (!s_warned) {
        s_warned = true;
        warn(st.mv);
        shown = true;
    }
    s_busy = false;
    return shown;
}

bool takeRedraw() {
    bool r   = s_redraw;
    s_redraw = false;
    return r;
}

}  // namespace low_battery
