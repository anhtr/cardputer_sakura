#include "ui.h"

#include "../app/sys_input.h"

namespace ui {

namespace {
constexpr int kTitleH = 20;
constexpr int kLineH  = 18;
// A function, not a global reference: a namespace-level `auto &D = M5Cardputer.Display`
// is initialized before M5Cardputer's constructor runs (static init order), which
// left it null and crashed the first screen call at boot.
M5GFX &D() { return M5.Display; }
}  // namespace

void begin() {
    D().setRotation(1);
    D().setFont(&fonts::Font2);
    D().setTextSize(1);
    D().setTextDatum(top_left);
}

void screen(const String &title) {
    D().fillScreen(TFT_BLACK);
    D().fillRect(0, 0, D().width(), kTitleH, TFT_NAVY);
    D().setTextColor(TFT_WHITE, TFT_NAVY);
    D().drawString(title, 4, 2);
}

void line(int row, const String &text, uint16_t color) {
    int y = kTitleH + 4 + row * kLineH;
    D().fillRect(0, y, D().width(), kLineH, TFT_BLACK);
    D().setTextColor(color, TFT_BLACK);
    D().drawString(text, 4, y);
}

void footer(const String &text) {
    int y = D().height() - kLineH;
    D().fillRect(0, y, D().width(), kLineH, TFT_BLACK);
    D().setTextColor(TFT_DARKGREY, TFT_BLACK);
    D().drawString(text, 4, y + 1);
}

void progress(int percent) {
    percent = constrain(percent, 0, 100);
    int y = D().height() - kLineH - 14;
    int w = D().width() - 8;
    D().drawRect(4, y, w, 10, TFT_WHITE);
    D().fillRect(6, y + 2, (w - 4) * percent / 100, 6, TFT_GREEN);
}

bool isEscape(const Keyboard_Class::KeysState &ks) { return ks.esc; }

bool pollKey() {
    M5Cardputer.update();
    sys_input::tick();
    auto &kb = M5Cardputer.Keyboard;
    return sys_input::keysForApp() && kb.isChange() && kb.isPressed();
}

bool waitForKey(uint32_t timeoutMs) {
    uint32_t start = millis();
    while (millis() - start < timeoutMs) {
        if (pollKey()) return true;
        delay(10);
    }
    return false;
}

bool prompt(const String &title, const String &label, String &value, bool mask) {
    // While Alt is held a masked value is shown in full; releasing it hides
    // it again (keysState() follows the keys on every update).
    bool reveal = false;
    auto redraw = [&]() {
        screen(title);
        line(0, label, TFT_LIGHTGREY);
        String shown = value;
        if (mask && !reveal && shown.length()) {
            // Show only the last typed character so typos are catchable.
            shown = "";
            for (size_t i = 0; i + 1 < value.length(); i++) shown += '*';
            shown += value[value.length() - 1];
        }
        if (shown.length() > 26) shown = shown.substring(shown.length() - 26);
        line(2, "> " + shown + "_", reveal ? TFT_YELLOW : TFT_GREEN);
        footer(mask ? "Enter=OK  Fn+`=cancel  Alt=show" : "Enter=OK  Fn+`=cancel");
    };
    redraw();
    while (true) {
        bool key = pollKey();
        bool alt = mask && sys_input::keysForApp() && M5Cardputer.Keyboard.keysState().alt;
        bool changed = alt != reveal;
        reveal       = alt;
        if (key) {
            auto ks = M5Cardputer.Keyboard.keysState();
            if (isEscape(ks)) return false;
            if (ks.enter) return true;
            if (ks.backspace || ks.del) {
                if (value.length()) value.remove(value.length() - 1);
                changed = true;
            } else if (!(mask && ks.alt)) {  // Alt only shows a password; it types nothing
                for (char c : ks.word) value += c;
                changed = changed || !ks.word.empty();
            }
        }
        if (changed) redraw();
        delay(10);
    }
}

}  // namespace ui
