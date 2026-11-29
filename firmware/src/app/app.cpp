// Home screen: lists the Lua apps on the SD card plus a few system items.
// Agents may restyle or extend this, but keep the system items reachable.
#include "app.h"

#include <M5Cardputer.h>
#include <SD.h>

#include <algorithm>
#include <vector>

#include "../runtime/lua_host.h"
#include "battery.h"
#include "../system/app_sync.h"
#include "../system/config.h"
#include "../system/launcher_link.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/updater.h"
#include "../system/version_name.h"
#include "../system/wifi_setup.h"

namespace {

enum class Kind { App, CheckUpdates, SyncApps, WiFi, BattLog, About, RetrySd, Launcher };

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

// About screen: full versions of the firmware, the app bundle and each app.
// Drawn by the launcher loop (no blocking loop), closed with any other key.
bool s_about        = false;
int s_aboutScroll   = 0;
std::vector<std::pair<String, String>> s_aboutRows;  // label, version

// ---------------------------------------------------------------- battery ---
// Battery icon at the right end of the title bar. The measuring happens in a
// background task (battery.cpp); this only draws its state. The icon shows
// which part of the discharge curve the battery is on, since a percentage
// from voltage alone would only be a guess:
//   H green: upper slope   M yellow: plateau   L red: the cliff, plug in soon
//   yellow bolt: charging (guessed)   grey, crossed out, "USB": switched off
// Press 'b' on the home screen to show the measured voltage instead.
constexpr uint32_t kBattDrawMs = 10000;
uint32_t s_battDrawn   = 0;
uint32_t s_battVersion = 0;
bool s_battShowVolts   = false;

void drawBattery() {
    auto &D = M5Cardputer.Display;
    constexpr int kW = 64, kH = 20;  // title bar height, see ui::screen
    D.fillRect(D.width() - kW, 0, kW, kH, TFT_NAVY);
    s_battDrawn = millis();
    battery::State st = battery::state();
    s_battVersion     = st.version;

    constexpr int bw = 20, bh = 10;
    int bx = D.width() - bw - 6, by = (kH - bh) / 2;
    D.setFont(&fonts::Font2);
    D.setTextDatum(middle_right);

    if (st.noBatt) {
        D.drawRect(bx, by, bw, bh, TFT_DARKGREY);
        D.fillRect(bx + bw, by + 3, 2, bh - 6, TFT_DARKGREY);
        D.drawLine(bx + 6, by + 1, bx + 13, by + 8, TFT_RED);
        D.drawLine(bx + 6, by + 8, bx + 13, by + 1, TFT_RED);
        D.setTextColor(TFT_WHITE, TFT_NAVY);
        D.drawString("USB", bx - 4, kH / 2);
    } else if (st.mv > 0) {
        uint16_t color = st.phase == battery::Phase::High ? TFT_GREEN
                       : st.phase == battery::Phase::Mid  ? TFT_YELLOW
                                                          : TFT_RED;
        const char *letter = st.phase == battery::Phase::High ? "H"
                           : st.phase == battery::Phase::Mid  ? "M"
                                                              : "L";
        D.drawRect(bx, by, bw, bh, TFT_WHITE);
        D.fillRect(bx + bw, by + 3, 2, bh - 6, TFT_WHITE);
        if (st.charging) {
            // A bolt instead of the fill: while charging, the voltage reads
            // higher than the battery really is, so no level is shown.
            D.fillTriangle(bx + 12, by + 1, bx + 6, by + 6, bx + 11, by + 6, TFT_YELLOW);
            D.fillTriangle(bx + 9, by + 4, bx + 14, by + 4, bx + 8, by + 9, TFT_YELLOW);
        } else {
            int pct  = (st.percent + 2) / 5 * 5;
            int fill = (bw - 4) * pct / 100;
            if (pct > 0 && fill < 1) fill = 1;
            D.fillRect(bx + 2, by + 2, fill, bh - 4, color);
        }
        char text[8];
        if (s_battShowVolts) snprintf(text, sizeof(text), "%.2fV", st.mv / 1000.0f);
        else snprintf(text, sizeof(text), "%s", st.charging ? "" : letter);
        D.setTextColor(s_battShowVolts ? TFT_WHITE : color, TFT_NAVY);
        D.drawString(text, bx - 4, kH / 2);
    }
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
    s_items.push_back({Kind::BattLog,
                       String("Battery log: ") + (battery::logging() ? "on" : "off"), ""});
    s_items.push_back({Kind::About, "About", ""});
    if (launcher_link::present()) s_items.push_back({Kind::Launcher, "Back to launcher", ""});
    s_sel = constrain(s_sel, 0, (int)s_items.size() - 1);
}

void drawAbout() {
    auto &D = M5Cardputer.Display;
    ui::screen("About");
    int n = s_aboutRows.size();
    s_aboutScroll = constrain(s_aboutScroll, 0, max(0, n - kRows));
    D.setFont(&fonts::Font2);
    for (int r = 0; r < kRows; r++) {
        int i = s_aboutScroll + r;
        if (i >= n) break;
        int y = 22 + r * kRowH;
        D.setTextColor(TFT_LIGHTGREY, TFT_BLACK);
        D.drawString(s_aboutRows[i].first, 6, y + 2);
        D.setTextColor(TFT_WHITE, TFT_BLACK);
        D.setTextDatum(top_right);
        D.drawString(s_aboutRows[i].second, D.width() - 6, y + 2);
        D.setTextDatum(top_left);
    }
    ui::footer(n > kRows ? ";/. scroll   other key: back" : "Any key: back");
}

void openAbout() {
    s_aboutRows.clear();
    s_aboutRows.push_back({"Firmware", FW_VERSION_NAME});
    String bundle = app_sync::installedName();
    s_aboutRows.push_back({"App bundle", bundle.length() ? bundle : String("-")});
    for (auto &it : s_items) {
        if (it.kind != Kind::App) continue;
        String v = app_sync::appVersion(it.folder);
        s_aboutRows.push_back({it.title, v.length() ? v : String("-")});
    }
    s_about       = true;
    s_aboutScroll = 0;
    drawAbout();
}

void draw() {
    auto &D = M5Cardputer.Display;
    String apps = app_sync::installedName();
    ui::screen("Apps  fw " + version_name::shortName(FW_VERSION_NAME) +
               (apps.length() ? "  apps " + version_name::shortName(apps) : String("")));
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
            battery::setActivity(("app:" + item.folder).c_str());
            lua_host::run(item.folder);
            ui::begin();  // apps may change fonts and colors
            break;
        case Kind::CheckUpdates:
            battery::setActivity("update");
            updater::checkNow(true);
            break;
        case Kind::SyncApps:
            battery::setActivity("update");
            updater::syncAppsNow();
            break;
        case Kind::WiFi:
            battery::setActivity("wifi setup");
            wifi_setup::reconfigure();
            break;
        case Kind::BattLog: battery::setLogging(!battery::logging()); break;
        case Kind::About: openAbout(); return;  // stays open until a key
        case Kind::RetrySd: storage::mount(); break;
        case Kind::Launcher: {
            String blocker = launcher_link::handoffBlocker();
            if (!blocker.length()) launcher_link::returnToLauncher(false);
            ui::screen("Back to launcher");
            ui::line(0, blocker, TFT_YELLOW);
            ui::line(1, "Power off and on instead.", TFT_YELLOW);
            ui::footer("Any key to continue");
            ui::waitForKey(10000);
            break;
        }
    }
    battery::setActivity("launcher");
    scan();
    draw();
}

}  // namespace

void app_setup() {
    battery::begin();
    scan();
    draw();
}

void app_redraw() {
    s_about = false;
    scan();  // an app sync may have added apps
    draw();
}

void app_loop() {
    if (battery::state().version != s_battVersion || millis() - s_battDrawn >= kBattDrawMs) {
        drawBattery();
    }
    auto &kb = M5Cardputer.Keyboard;
    if (!(kb.isChange() && kb.isPressed())) {
        delay(5);
        return;
    }
    auto ks = kb.keysState();
    if (s_about) {
        int maxScroll = max(0, (int)s_aboutRows.size() - kRows);
        if (ks.up || kb.isKeyPressed(';')) {
            if (s_aboutScroll > 0) s_aboutScroll--;
            drawAbout();
        } else if (ks.down || kb.isKeyPressed('.')) {
            if (s_aboutScroll < maxScroll) s_aboutScroll++;
            drawAbout();
        } else {
            s_about = false;
            draw();
        }
        return;
    }
    int n = s_items.size();
    if (ks.up || kb.isKeyPressed(';')) {
        s_sel = (s_sel + n - 1) % n;
        draw();
    } else if (ks.down || kb.isKeyPressed('.')) {
        s_sel = (s_sel + 1) % n;
        draw();
    } else if (ks.enter) {
        open(s_items[s_sel]);
    } else if (kb.isKeyPressed('u')) {
        battery::setActivity("update");
        updater::checkNow(true);
        battery::setActivity("launcher");
        draw();
    } else if (kb.isKeyPressed('b')) {
        s_battShowVolts = !s_battShowVolts;
        drawBattery();
    } else if (kb.isKeyPressed('w')) {
        battery::setActivity("wifi setup");
        wifi_setup::reconfigure();
        battery::setActivity("launcher");
        draw();
    }
}
