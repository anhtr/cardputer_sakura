// Home screen: lists the Lua apps on the SD card plus a few system items.
// Agents may restyle or extend this, but keep the system items reachable.
#include "app.h"

#include <M5Cardputer.h>
#include <SD.h>

#include <algorithm>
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
// So the percentage below is an estimate. To keep it honest and steady:
//   - readings are averaged (a single ADC sample jumps by tens of mV),
//   - voltage is mapped with a typical 1-cell LiPo discharge curve instead of a
//     straight line (the curve is flat in the middle, steep at both ends),
//   - the number is shown in 5% steps, since it is not better than that.
// Press 'b' on the home screen to show the measured voltage instead.
constexpr uint32_t kBattSampleMs = 1000;
constexpr uint32_t kBattDrawMs   = 10000;
float s_battMv       = 0;  // smoothed voltage, 0 = no reading yet
uint32_t s_battNext  = 0;
uint32_t s_battDrawn = 0;
bool s_battShowVolts = false;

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

// Takes a reading when one is due. Call often; it is cheap between samples.
void battSample() {
    uint32_t now = millis();
    if (s_battMv > 0 && (int32_t)(now - s_battNext) < 0) return;
    s_battNext = now + kBattSampleMs;
    int mv     = M5Cardputer.Power.getBatteryVoltage();
    if (mv < 2500 || mv > 5000) return;  // no battery or a bad read
    // Big jump (charger plugged or unplugged): follow it at once. Otherwise
    // average over roughly the last 20 readings.
    if (s_battMv <= 0 || fabsf(mv - s_battMv) > 250) s_battMv = mv;
    else s_battMv += (mv - s_battMv) * 0.05f;
}

// Draws the indicator at the right end of the title bar.
void drawBattery() {
    auto &D = M5Cardputer.Display;
    constexpr int kW = 64, kH = 20;  // title bar height, see ui::screen
    int x0 = D.width() - kW;
    D.fillRect(x0, 0, kW, kH, TFT_NAVY);
    s_battDrawn = millis();
    if (s_battMv <= 0) return;

    int pct = (battPercent(s_battMv) + 2) / 5 * 5;
    BattPhase phase = battPhase(s_battMv);
    uint16_t color  = phase == BattPhase::Green ? TFT_GREEN
                    : phase == BattPhase::Yellow ? TFT_YELLOW
                                                 : TFT_RED;

    // Battery outline with a nub on the right, filled by charge.
    constexpr int bw = 20, bh = 10;
    int bx = D.width() - bw - 6, by = (kH - bh) / 2;
    D.drawRect(bx, by, bw, bh, TFT_WHITE);
    D.fillRect(bx + bw, by + 3, 2, bh - 6, TFT_WHITE);
    int fill = (bw - 4) * pct / 100;
    if (pct > 0 && fill < 1) fill = 1;
    D.fillRect(bx + 2, by + 2, fill, bh - 4, color);

    char text[8];
    if (s_battShowVolts) snprintf(text, sizeof(text), "%.2fV", s_battMv / 1000.0f);
    else snprintf(text, sizeof(text), "%d%%", pct);
    D.setFont(&fonts::Font2);
    D.setTextDatum(middle_right);
    D.setTextColor(TFT_WHITE, TFT_NAVY);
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
    scan();
    draw();
}

}  // namespace

void app_setup() {
    scan();
    draw();
}

void app_redraw() {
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
        draw();
    } else if (kb.isKeyPressed('b')) {
        s_battShowVolts = !s_battShowVolts;
        drawBattery();
    } else if (kb.isKeyPressed('w')) {
        wifi_setup::reconfigure();
        draw();
    }
}
