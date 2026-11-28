// Home screen: lists the Lua apps on the SD card plus a few system items.
// Agents may restyle or extend this, but keep the system items reachable.
#include "app.h"

#include <M5Cardputer.h>
#include <SD.h>

#include <algorithm>
#include <cstring>
#include <vector>

#include "../runtime/lua_host.h"
#include "../system/app_sync.h"
#include "../system/config.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/updater.h"
#include "../system/wifi_setup.h"

namespace {

enum class Kind { App, CheckUpdates, SyncApps, WiFi, RetrySd };

struct Item {
    Kind kind;
    String title;
    String folder;  // for apps
};

std::vector<Item> s_items;
int s_sel    = 0;
int s_scroll = 0;
constexpr int kRows = 5;
constexpr int kRowH = 20;

// ---------------------------------------------------------------- battery ---
// The Cardputer ADV has no fuel gauge: the only thing the firmware can measure
// is battery voltage, through a 1:2 divider on GPIO10 and the ESP32-S3 ADC.
// So instead of a percentage the indicator shows which part of the discharge
// curve the battery is on: H (upper slope), M (plateau) or L (the cliff).
//   - readings are averaged (a single ADC sample jumps by tens of mV),
//   - the icon fill uses a typical 1-cell LiPo discharge curve, in 5% steps.
// Press 'b' on the home screen to show the measured voltage instead.
//
// Charging can't be read directly either: the charger's status pins are not
// wired to the ESP32 and USB 5 V reaches no GPIO. It is guessed from the
// voltage, which only rises while charging (see battSample).
constexpr uint32_t kReadMs       = 10;    // one ADC reading about every 10 ms
constexpr uint32_t kBattSampleMs = 1000;  // summed up once a second
constexpr uint32_t kBattDrawMs   = 10000;
float s_battMv       = 0;  // smoothed voltage, 0 = no reading yet
float s_battSlow     = 0;  // much slower average (~8 min), for the plug-in test
uint32_t s_battNext  = 0;  // end of the current one-second window
uint32_t s_readNext  = 0;
int s_winGood = 0, s_winBad = 0, s_winLo = 0, s_winHi = 0;
float s_winSum = 0;

// Battery switched off. With the side switch off and USB plugged in, the
// battery is disconnected (two back-to-back MOSFETs) and the device runs on
// USB. GPIO10 then measures the charger's output with no battery on it. Not
// tested on a device yet; such chargers usually do one of two things:
//   - no valid reading at all, or
//   - a fast sawtooth near 4.05 to 4.2 V (charge a capacitor, stop, it
//     drains through the divider, charge again), many times a second.
// A real battery moves slowly, so: 5 seconds in a row that are invalid, or
// high with a wide spread inside the second, mean "no battery". 5 seconds of
// normal readings end it. Since only USB can power the device in that state,
// turning the switch back on is a plug-in: it shows charging right away.
constexpr int kNoBattRangeMv = 120;
constexpr int kNoBattMinMv   = 3950;
constexpr int kNoBattSecs    = 5;
bool s_noBatt     = false;
int s_noBattSecs  = 0;
int s_battOkSecs  = 0;
uint32_t s_battDrawn = 0;
bool s_battShowVolts = false;

// Charging guess.
//   Plug in:  the load moves to USB and current flows in, so the voltage
//             steps up. Seen as one-second means well above both the short and
//             the long average for a few seconds in a row. (Comparing with
//             the long average too means a voltage recovering after a heavy
//             load is not mistaken for a plug-in.)
//   Unplug:   while charging, the reverse step down. While not charging, a
//             step down is just load and is only averaged.
//   Already plugged in at boot (no step to see): a steady rise over the last
//             10 minutes, which doesn't happen on battery.
// When charging finishes the voltage stops rising and slowly settles; the
// falling trend then clears the bolt, and the icon shows H (full).
constexpr int kStepMv        = 60;  // how far a reading must be from the average
constexpr int kStepCount     = 5;   // ...for this many readings in a row
constexpr uint32_t kTrendMs  = 60000;
constexpr int kTrendN        = 11;  // 11 minute averages = 10 minutes of trend
constexpr int kRiseMv        = 15;  // rise over 10 min that means charging
constexpr int kFallMv        = 10;  // fall over 10 min that means not charging
bool s_charging    = false;
int s_stepUp       = 0;
int s_stepDown     = 0;
float s_trend[kTrendN];
int s_trendLen     = 0;
uint32_t s_trendNext = 0;

// Icon color follows the three parts of the discharge curve, decided by the
// averaged voltage. Each boundary has 20 mV of hysteresis so the color does
// not flicker when the voltage sits right on it.
//   green:  upper slope, 100% to 50%      (above 3.80 V)
//   yellow: flat plateau, 50% to ~15%     (3.65 V to 3.80 V)
//   red:    start of the cliff, below ~15% (below 3.65 V): plug in soon
enum class BattPhase { Unknown, Green, Yellow, Red };
BattPhase s_battPhase = BattPhase::Unknown;
constexpr int kPlateauMv = 3800;
constexpr int kCliffMv   = 3650;
constexpr int kHystMv    = 20;

BattPhase battPhase(float mv) {
    BattPhase p = mv >= kPlateauMv ? BattPhase::Green
                : mv >= kCliffMv   ? BattPhase::Yellow
                                   : BattPhase::Red;
    switch (s_battPhase) {  // stay put unless clearly past the boundary
        case BattPhase::Green:
            if (p != BattPhase::Green && mv > kPlateauMv - kHystMv) p = BattPhase::Green;
            break;
        case BattPhase::Yellow:
            if (p == BattPhase::Green && mv < kPlateauMv + kHystMv) p = BattPhase::Yellow;
            if (p == BattPhase::Red && mv > kCliffMv - kHystMv) p = BattPhase::Yellow;
            break;
        case BattPhase::Red:
            if (p != BattPhase::Red && mv < kCliffMv + kHystMv) p = BattPhase::Red;
            break;
        case BattPhase::Unknown: break;
    }
    return s_battPhase = p;
}

// Resting voltage (mV) to state of charge (%) for a typical LiPo cell under a
// light load like this device's. Only a guide: cells differ and age.
struct CurvePoint { int mv; int pct; };
constexpr CurvePoint kCurve[] = {
    {3300, 0},  {3500, 5},  {3610, 10}, {3690, 20}, {3730, 30}, {3770, 40},
    {3800, 50}, {3850, 60}, {3910, 70}, {3980, 80}, {4060, 90}, {4150, 100},
};

int battPercent(float mv) {
    constexpr int n = sizeof(kCurve) / sizeof(kCurve[0]);
    if (mv <= kCurve[0].mv) return 0;
    if (mv >= kCurve[n - 1].mv) return 100;
    for (int i = 1; i < n; i++) {
        if (mv <= kCurve[i].mv) {
            const auto &a = kCurve[i - 1], &b = kCurve[i];
            return a.pct + (int)((mv - a.mv) * (b.pct - a.pct) / (b.mv - a.mv));
        }
    }
    return 100;
}

// Forgets the averages. Call after anything that kept the launcher from
// sampling for a while (an app, an update), so a change in load during that
// time is not mistaken for plugging in or unplugging. Keeps the charging guess.
void battReset() {
    s_battNext = 0;
    s_winGood = s_winBad = 0;
    s_winSum   = 0;
    s_battMv   = 0;
    s_battSlow = 0;
    s_stepUp   = 0;
    s_stepDown = 0;
    s_trendLen = 0;
}

void trendPush(float mv) {
    if (s_trendLen == kTrendN) {
        memmove(s_trend, s_trend + 1, sizeof(float) * (kTrendN - 1));
        s_trendLen--;
    }
    s_trend[s_trendLen++] = mv;
    if (s_trendLen < kTrendN) return;
    float change = s_trend[kTrendN - 1] - s_trend[0];
    // Charging rises at a steady pace; a battery recovering after a heavy
    // load also rises, but most of it in the first minutes. So the rise must
    // continue through the last 5 minutes too.
    float late = s_trend[kTrendN - 1] - s_trend[kTrendN / 2];
    if (change >= kRiseMv && late >= kRiseMv * 0.4f) s_charging = true;
    else if (change <= -kFallMv) s_charging = false;
}

void drawBattery();

// One second of readings: its mean, its spread (max - min), and whether most
// readings were valid.
void battSecond(bool valid, float mv, int range) {
    uint32_t now = millis();

    bool looksNone = !valid || (mv >= kNoBattMinMv && range >= kNoBattRangeMv);
    if (looksNone) {
        s_battOkSecs = 0;
        if (!s_noBatt && ++s_noBattSecs >= kNoBattSecs) {
            s_noBatt     = true;
            s_charging   = false;
            s_battMv = s_battSlow = 0;
            s_stepUp = s_stepDown = 0;
            s_trendLen = 0;
            drawBattery();
        }
        return;  // never average these in
    }
    s_noBattSecs = 0;
    if (s_noBatt) {
        if (++s_battOkSecs < kNoBattSecs) return;
        s_noBatt   = false;
        s_charging = true;  // the switch went on while USB powers the device
        s_battMv   = 0;     // start the averages fresh below
    }

    if (s_battMv <= 0) {
        s_battMv = s_battSlow = mv;
        s_trendNext = now + kTrendMs;
        drawBattery();  // the first value: show it now, not at the next redraw
        return;
    }

    // A step: several readings in a row far from the average.
    float diff = mv - s_battMv;
    bool up    = !s_charging && mv - std::max(s_battMv, s_battSlow) > kStepMv;
    bool down  = s_charging && diff < -kStepMv;
    s_stepUp   = up ? s_stepUp + 1 : 0;
    s_stepDown = down ? s_stepDown + 1 : 0;
    if (s_stepUp >= kStepCount || s_stepDown >= kStepCount) {
        s_charging = s_stepUp > 0;
        s_battMv = s_battSlow = mv;  // follow the step at once
        s_stepUp = s_stepDown = 0;
        s_trendLen = 0;   // the old trend is from before the step
        drawBattery();
        return;
    }
    // While a possible step is being confirmed, hold the averages still, or
    // they would creep toward the new level and hide the step.
    if (s_stepUp || s_stepDown) return;
    // Otherwise average over roughly the last 20 seconds (and 500 seconds
    // for the slow one).
    s_battMv += diff * 0.05f;
    s_battSlow += (mv - s_battSlow) * 0.002f;

    if ((int32_t)(now - s_trendNext) >= 0) {
        s_trendNext = now + kTrendMs;
        bool was    = s_charging;
        trendPush(s_battMv);
        if (s_charging != was) drawBattery();
    }
}

// Takes a reading when one is due and sums up each second. Call often; it is
// cheap between readings.
void battSample() {
    uint32_t now = millis();
    if (s_battNext == 0) s_battNext = now + kBattSampleMs;
    if ((int32_t)(now - s_readNext) >= 0) {
        s_readNext = now + kReadMs;
        int mv     = M5Cardputer.Power.getBatteryVoltage();
        if (mv < 2500 || mv > 5000) {
            s_winBad++;
        } else {
            if (s_winGood == 0 || mv < s_winLo) s_winLo = mv;
            if (s_winGood == 0 || mv > s_winHi) s_winHi = mv;
            s_winSum += mv;
            s_winGood++;
        }
    }
    if ((int32_t)(now - s_battNext) < 0) return;
    s_battNext = now + kBattSampleMs;
    if (s_winGood + s_winBad == 0) return;  // the launcher was busy all second
    bool valid = s_winGood >= s_winBad;
    battSecond(valid, valid ? s_winSum / s_winGood : 0, valid ? s_winHi - s_winLo : 0);
    s_winGood = s_winBad = 0;
    s_winSum  = 0;
}

// Draws the indicator at the right end of the title bar.
void drawBattery() {
    auto &D = M5Cardputer.Display;
    constexpr int kW = 64, kH = 20;  // title bar height, see ui::screen
    int x0 = D.width() - kW;
    D.fillRect(x0, 0, kW, kH, TFT_NAVY);
    s_battDrawn = millis();

    constexpr int bw = 20, bh = 10;
    int bx = D.width() - bw - 6, by = (kH - bh) / 2;
    D.setFont(&fonts::Font2);
    D.setTextDatum(middle_right);

    if (s_noBatt) {
        // Battery switched off: grey outline crossed out, running on USB.
        D.drawRect(bx, by, bw, bh, TFT_DARKGREY);
        D.fillRect(bx + bw, by + 3, 2, bh - 6, TFT_DARKGREY);
        D.drawLine(bx + 6, by + 1, bx + 13, by + 8, TFT_RED);
        D.drawLine(bx + 6, by + 8, bx + 13, by + 1, TFT_RED);
        D.setTextColor(TFT_WHITE, TFT_NAVY);
        D.drawString("USB", bx - 4, kH / 2);
        D.setTextDatum(top_left);
        return;
    }
    if (s_battMv <= 0) {
        D.setTextDatum(top_left);
        return;
    }

    BattPhase phase = battPhase(s_battMv);
    uint16_t color  = phase == BattPhase::Green ? TFT_GREEN
                    : phase == BattPhase::Yellow ? TFT_YELLOW
                                                 : TFT_RED;
    const char *letter = phase == BattPhase::Green ? "H"
                       : phase == BattPhase::Yellow ? "M"
                                                    : "L";

    // Battery outline with a nub on the right.
    D.drawRect(bx, by, bw, bh, TFT_WHITE);
    D.fillRect(bx + bw, by + 3, 2, bh - 6, TFT_WHITE);

    if (s_charging) {
        // A lightning bolt instead of the fill: while charging, the voltage
        // reads higher than the battery really is, so no level is shown.
        D.fillTriangle(bx + 12, by + 1, bx + 6, by + 6, bx + 11, by + 6, TFT_YELLOW);
        D.fillTriangle(bx + 9, by + 4, bx + 14, by + 4, bx + 8, by + 9, TFT_YELLOW);
    } else {
        int pct  = (battPercent(s_battMv) + 2) / 5 * 5;
        int fill = (bw - 4) * pct / 100;
        if (pct > 0 && fill < 1) fill = 1;
        D.fillRect(bx + 2, by + 2, fill, bh - 4, color);
    }

    char text[8];
    if (s_battShowVolts) snprintf(text, sizeof(text), "%.2fV", s_battMv / 1000.0f);
    else snprintf(text, sizeof(text), "%s", s_charging ? "" : letter);
    D.setTextColor(s_battShowVolts ? TFT_WHITE : color, TFT_NAVY);
    D.drawString(text, bx - 4, kH / 2);
    D.setTextDatum(top_left);
}

String readTitle(const String &folder) {
    File f = SD.open(String(storage::kAppsRel) + "/" + folder + "/title.txt", FILE_READ);
    if (f) {
        String t = f.readStringUntil('\n');
        f.close();
        t.trim();
        if (t.length()) return t;
    }
    // Plain-source app copied onto the card by hand: use its first comment line.
    f = SD.open(String(storage::kAppsRel) + "/" + folder + "/main.lua", FILE_READ);
    if (f) {
        String t = f.readStringUntil('\n');
        f.close();
        t.trim();
        if (t.startsWith("--")) {
            while (t.startsWith("-")) t.remove(0, 1);
            t.trim();
            if (t.length()) return t;
        }
    }
    return folder;
}

void scan() {
    s_items.clear();
    if (storage::mount()) {
        File dir = SD.open(storage::kAppsRel);
        if (dir) {
            for (File e = dir.openNextFile(); e; e = dir.openNextFile()) {
                String name = e.name();
                bool isDir  = e.isDirectory();
                e.close();
                if (!isDir || name.startsWith(".")) continue;
                String base = String(storage::kAppsRel) + "/" + name;
                if (SD.exists(base + "/main.luac") || SD.exists(base + "/main.lua")) {
                    s_items.push_back({Kind::App, readTitle(name), name});
                }
            }
            dir.close();
        }
        std::sort(s_items.begin(), s_items.end(),
                  [](const Item &a, const Item &b) { return a.title.compareTo(b.title) < 0; });
    } else {
        s_items.push_back({Kind::RetrySd, "No SD card: retry", ""});
    }
    s_items.push_back({Kind::CheckUpdates, "Check for updates", ""});
    s_items.push_back({Kind::SyncApps, "Re-download apps", ""});
    s_items.push_back({Kind::WiFi, "Wi-Fi settings", ""});
    s_sel = constrain(s_sel, 0, (int)s_items.size() - 1);
}

void draw() {
    auto &D = M5Cardputer.Display;
    ui::screen("Apps  fw v" + String(FW_VERSION) + " apps v" + String(app_sync::installedVersion()));
    battSample();
    drawBattery();
    if (s_sel < s_scroll) s_scroll = s_sel;
    if (s_sel >= s_scroll + kRows) s_scroll = s_sel - kRows + 1;
    D.setFont(&fonts::Font2);
    for (int r = 0; r < kRows; r++) {
        int i = s_scroll + r;
        if (i >= (int)s_items.size()) break;
        int y         = 22 + r * kRowH;
        bool selected = i == s_sel;
        bool system   = s_items[i].kind != Kind::App;
        uint16_t bg   = selected ? TFT_DARKCYAN : TFT_BLACK;
        uint16_t fg   = system ? TFT_LIGHTGREY : TFT_WHITE;
        D.fillRect(0, y, D.width(), kRowH, bg);
        D.setTextColor(fg, bg);
        D.drawString((system ? "* " : "> ") + s_items[i].title, 6, y + 2);
    }
    ui::footer(";/. move   Enter open");
}

void open(const Item &item) {
    switch (item.kind) {
        case Kind::App:
            lua_host::run(item.folder);
            ui::begin();  // apps may change fonts and colors
            break;
        case Kind::CheckUpdates: updater::checkNow(true); break;
        case Kind::SyncApps: updater::syncAppsNow(); break;
        case Kind::WiFi: wifi_setup::reconfigure(); break;
        case Kind::RetrySd: storage::mount(); break;
    }
    battReset();
    scan();
    draw();
}

}  // namespace

void app_setup() {
    scan();
    draw();
}

void app_redraw() {
    battReset();  // the update check may have run a while
    scan();  // an app sync may have added apps
    draw();
}

void app_loop() {
    battSample();
    if (millis() - s_battDrawn >= kBattDrawMs) drawBattery();
    auto &kb = M5Cardputer.Keyboard;
    if (!(kb.isChange() && kb.isPressed())) {
        delay(5);
        return;
    }
    auto ks = kb.keysState();
    int n   = s_items.size();
    if (ks.up || kb.isKeyPressed(';')) {
        s_sel = (s_sel + n - 1) % n;
        draw();
    } else if (ks.down || kb.isKeyPressed('.')) {
        s_sel = (s_sel + 1) % n;
        draw();
    } else if (ks.enter) {
        open(s_items[s_sel]);
    } else if (kb.isKeyPressed('u')) {
        updater::checkNow(true);
        battReset();
        draw();
    } else if (kb.isKeyPressed('b')) {
        s_battShowVolts = !s_battShowVolts;
        drawBattery();
    } else if (kb.isKeyPressed('w')) {
        wifi_setup::reconfigure();
        battReset();
        draw();
    }
}
