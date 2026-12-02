// Home screen: lists the Lua apps on the SD card, then one "Settings" entry
// that opens the system items (updates, Wi-Fi, About, ...). Agents may restyle
// or extend this, but keep the system items reachable.
#include "app.h"

#include <M5Cardputer.h>
#include <SD.h>

#include <algorithm>
#include <vector>

#include "../runtime/lua_host.h"
#include "battery.h"
#include "device_log.h"
#include "clock_sync.h"
#include "events.h"
#include "file_sync.h"
#include "low_battery.h"
#include "memreport.h"
#include "net_policy.h"
#include "sys_input.h"
#include "../system/app_sync.h"
#include "../system/config.h"
#include "../system/launcher_link.h"
#include "../system/secrets.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/updater.h"
#include "../system/version_name.h"
#include "../system/wifi_setup.h"

namespace {

enum class Kind { App, Settings, CheckUpdates, SyncApps, WiFi, WifiMode, Passphrase, FileSync, DeviceLog, EventLog, MemReport, About, RetrySd, Launcher };

struct Item {
    Kind kind;
    String title;
    String folder;  // for apps
};

std::vector<Item> s_apps;   // apps found on the SD card, sorted by title
bool s_sdOk = false;
std::vector<Item> s_items;  // what the current list shows (home or Settings)
int s_sel    = 0;
int s_scroll = 0;
bool s_inSettings = false;
int s_homeSel     = 0;  // home row to return to when leaving Settings
constexpr int kRows = 5;
constexpr int kRowH = 20;

// About screen: full versions of the firmware, the app bundle and each app.
// Drawn by the launcher loop (no blocking loop), closed with any other key.
bool s_about        = false;
int s_aboutScroll   = 0;
std::vector<std::pair<String, String>> s_aboutRows;  // label, version

// ---------------------------------------------------------------- battery ---
// Battery icon at the right end of the title bar, in a 20x20 square (mockups
// in docs/mockups/). The measuring happens in a background task
// (battery.cpp); this only draws its state.
//   Upright battery filled with the phase color, its letter inside:
//     H green: above 50%   M yellow: 50% to 15%   L red: below 15%, plug in
//   Right of it, the drain, in three fixed slots filled from the top:
//     one arrow low, two medium, three high; three circles: not known yet
//   White outline with a yellow bolt: charging (guessed; no phase, since the
//   voltage reads high while charging). Grey with a red X: battery switched
//   off, running on USB. Grey with "?": no reading yet.
// Press 'b' on the home screen to also show the voltage and the drain rate.
constexpr uint32_t kBattDrawMs = 10000;
uint32_t s_battDrawn   = 0;
uint32_t s_battVersion = 0;
bool s_battShowVolts   = false;

// The battery outline or fill: a 5x2 cap on a 11x16 body, corners cut, all
// inside the square with a 1 px margin top and bottom.
void drawBatteryShape(int x, int y, uint16_t color, bool filled) {
    auto &D = M5Cardputer.Display;
    D.fillRect(x + 3, y + 1, 5, 2, color);
    if (filled) D.fillRect(x, y + 3, 11, 16, color);
    else D.drawRect(x, y + 3, 11, 16, color);
    D.drawPixel(x, y + 3, TFT_NAVY);
    D.drawPixel(x + 10, y + 3, TFT_NAVY);
    D.drawPixel(x, y + 18, TFT_NAVY);
    D.drawPixel(x + 10, y + 18, TFT_NAVY);
}

void drawBatteryLetter(int x, int y, const char *letter, uint16_t color, uint16_t bg) {
    auto &D = M5Cardputer.Display;
    D.setFont(&fonts::Font0);  // 5x7 glyphs
    D.setTextDatum(top_left);
    D.setTextColor(color, bg);
    D.drawString(letter, x + 3, y + 7);
}

// Drain column: slots at y+2, y+8, y+14, each 4 px tall, 7 px wide.
void drawDrain(int x, int y, int level, uint16_t dotColor) {
    auto &D = M5Cardputer.Display;
    for (int i = 0; i < 3; i++) {
        int ty = y + 2 + i * 6;
        if (level == 0) {
            D.fillCircle(x + 16, ty + 2, 2, dotColor);
        } else if (i < level) {
            D.fillTriangle(x + 13, ty, x + 19, ty, x + 16, ty + 3, TFT_WHITE);
        }
    }
}

void drawBattery() {
    auto &D = M5Cardputer.Display;
    constexpr int kW = 64, kH = 20;  // title bar height, see ui::screen
    D.fillRect(D.width() - kW, 0, kW, kH, TFT_NAVY);
    s_battDrawn = millis();
    battery::State st = battery::state();
    s_battVersion     = st.version;

    const int x = D.width() - 20 - 4, y = 0;  // the 20x20 square
    if (st.noBatt) {
        drawBatteryShape(x, y, TFT_DARKGREY, false);
        D.drawLine(x + 2, y + 7, x + 8, y + 13, TFT_RED);
        D.drawLine(x + 8, y + 7, x + 2, y + 13, TFT_RED);
    } else if (st.mv <= 0) {
        drawBatteryShape(x, y, TFT_DARKGREY, false);
        drawBatteryLetter(x, y, "?", TFT_LIGHTGREY, TFT_NAVY);
        drawDrain(x, y, 0, TFT_DARKGREY);
    } else if (st.charging) {
        drawBatteryShape(x, y, TFT_WHITE, false);
        D.fillTriangle(x + 7, y + 6, x + 3, y + 10, x + 6, y + 10, TFT_YELLOW);
        D.fillTriangle(x + 4, y + 10, x + 8, y + 10, x + 3, y + 15, TFT_YELLOW);
    } else {
        uint16_t color = st.phase == battery::Phase::High ? TFT_GREEN
                       : st.phase == battery::Phase::Mid  ? TFT_YELLOW
                                                          : TFT_RED;
        const char *letter = st.phase == battery::Phase::High ? "H"
                           : st.phase == battery::Phase::Mid  ? "M"
                                                              : "L";
        drawBatteryShape(x, y, color, true);
        drawBatteryLetter(x, y, letter, st.phase == battery::Phase::Low ? TFT_WHITE : TFT_BLACK,
                          color);
        drawDrain(x, y, st.drainLevel, TFT_LIGHTGREY);
    }

    if (s_battShowVolts && st.mv > 0) {
        // Two small lines left of the square: voltage, then drain rate.
        char volts[8], rate[10];
        snprintf(volts, sizeof(volts), "%.2fV", st.mv / 1000.0f);
        if (st.drainPctH >= 0) snprintf(rate, sizeof(rate), "%.1f%%/h", st.drainPctH);
        else snprintf(rate, sizeof(rate), "--%%/h");
        D.setFont(&fonts::Font0);
        D.setTextDatum(top_right);
        D.setTextColor(TFT_WHITE, TFT_NAVY);
        D.drawString(volts, x - 3, 2);
        D.drawString(rate, x - 3, 11);
    }
    D.setFont(&fonts::Font2);  // what the rest of the home screen uses
    D.setTextDatum(top_left);
}

// ------------------------------------------------------------------ wi-fi ---
// Wi-Fi state left of the battery in the title bar, three signal bars:
//   white: connected   yellow: connecting   dark grey: off
// (net_policy.h decides when Wi-Fi is on.)
net_policy::State s_wifiDrawn = net_policy::State::Off;

void drawWifi() {
    auto &D = M5Cardputer.Display;
    const int x = D.width() - 82, y = 0;  // 11x20, clear of the title text and battery
    D.fillRect(x, y, 11, 20, TFT_NAVY);
    s_wifiDrawn = net_policy::state();
    uint16_t c  = s_wifiDrawn == net_policy::State::Connected    ? TFT_WHITE
                : s_wifiDrawn == net_policy::State::Connecting ? TFT_YELLOW
                                                                : TFT_DARKGREY;
    for (int i = 0; i < 3; i++) {
        int h = 4 + i * 4;
        D.fillRect(x + i * 4, y + 16 - h, 3, h, c);
    }
}

// What the app declared it needs from the network: network.txt (written by
// tools/pack_apps.py from its "-- network:" line), or for a plain-source app
// copied by hand, that line in main.lua itself. None if neither says.
memory_policy::Network readNetwork(const String &folder) {
    String base = String(storage::kAppsRel) + "/" + folder;
    File f      = SD.open(base + "/network.txt", FILE_READ);
    if (f) {
        String t = f.readStringUntil('\n');
        f.close();
        return memory_policy::parseNetwork(t.c_str());
    }
    f = SD.open(base + "/main.lua", FILE_READ);
    if (!f) return memory_policy::Network::None;
    memory_policy::Network n = memory_policy::Network::None;
    for (int i = 0; i < 10 && f.available(); i++) {
        String t = f.readStringUntil('\n');
        t.trim();
        if (!t.startsWith("--")) break;
        while (t.startsWith("-")) t.remove(0, 1);
        t.trim();
        String low = t;
        low.toLowerCase();
        if (low.startsWith("network")) {
            low.remove(0, 7);
            low.trim();
            if (low.startsWith(":")) low.remove(0, 1);
            low.trim();
            n = memory_policy::parseNetwork(low.c_str());
            break;
        }
    }
    f.close();
    return n;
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

void scanApps() {
    s_apps.clear();
    s_sdOk = storage::mount();
    if (s_sdOk) {
        File dir = SD.open(storage::kAppsRel);
        if (dir) {
            for (File e = dir.openNextFile(); e; e = dir.openNextFile()) {
                String name = e.name();
                bool isDir  = e.isDirectory();
                e.close();
                if (!isDir || name.startsWith(".")) continue;
                String base = String(storage::kAppsRel) + "/" + name;
                if (SD.exists(base + "/main.luac") || SD.exists(base + "/main.lua")) {
                    s_apps.push_back({Kind::App, readTitle(name), name});
                }
            }
            dir.close();
        }
        std::sort(s_apps.begin(), s_apps.end(),
                  [](const Item &a, const Item &b) { return a.title.compareTo(b.title) < 0; });
    }
}

void buildItems() {
    s_items.clear();
    if (!s_inSettings) {
        s_items = s_apps;
        if (!s_sdOk) s_items.push_back({Kind::RetrySd, "No SD card: retry", ""});
        s_items.push_back({Kind::Settings, "Settings", ""});
        s_sel = constrain(s_sel, 0, (int)s_items.size() - 1);
        return;
    }
    s_items.push_back({Kind::CheckUpdates, "Check for updates", ""});
    s_items.push_back({Kind::SyncApps, "Re-download apps", ""});
    s_items.push_back({Kind::WiFi, "Wi-Fi settings", ""});
    s_items.push_back({Kind::WifiMode,
                       String("Wi-Fi: ") + (net_policy::onDemand() ? "only when needed" : "always on"),
                       ""});
    s_items.push_back({Kind::Passphrase, "Device passphrase", ""});
    s_items.push_back({Kind::FileSync, "File sync", ""});
    s_items.push_back({Kind::DeviceLog,
                       String("Device log: ") + (device_log::logging() ? "on" : "off"), ""});
    s_items.push_back({Kind::EventLog,
                       String("Event log: ") + (events::logging() ? "on" : "off"), ""});
    s_items.push_back({Kind::MemReport, "Memory report", ""});
    s_items.push_back({Kind::About, "About", ""});
    s_items.push_back({Kind::Launcher, "Back to launcher", ""});
    s_sel = constrain(s_sel, 0, (int)s_items.size() - 1);
}

void scan() {
    scanApps();
    buildItems();
}

void draw();

void enterSettings() {
    s_homeSel    = s_sel;
    s_inSettings = true;
    s_sel        = 0;
    s_scroll     = 0;
    buildItems();
    draw();
}

void leaveSettings() {
    s_inSettings = false;
    s_sel        = s_homeSel;
    buildItems();
    draw();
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
    for (auto &it : s_apps) {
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
    if (s_inSettings)
        ui::screen("Settings");
    else
        ui::screen("Apps fw " + version_name::shortName(FW_VERSION_NAME) +
                   (apps.length() ? " apps " + version_name::shortName(apps) : String("")));
    drawBattery();
    drawWifi();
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
    ui::footer(s_inSettings ? ";/. move   Enter open   Del back" : ";/. move   Enter open");
}

void open(const Item &item) {
    switch (item.kind) {
        case Kind::App: {
            memory_policy::Network need = readNetwork(item.folder);
            net_policy::beforeApp(need);
            device_log::setActivity(("app:" + item.folder).c_str(),
                                 app_sync::appVersion(item.folder).c_str());
            lua_host::run(item.folder, need);
            ui::begin();  // apps may change fonts and colors
            net_policy::afterApp();
            break;
        }
        case Kind::Settings: enterSettings(); return;
        case Kind::CheckUpdates:
            device_log::setActivity("update");
            updater::checkNow(true);
            break;
        case Kind::SyncApps:
            device_log::setActivity("update");
            updater::syncAppsNow();
            break;
        case Kind::WiFi:
            device_log::setActivity("wifi setup");
            wifi_setup::settings();
            break;
        case Kind::Passphrase:
            device_log::setActivity("passphrase");
            secrets::settings();
            break;
        case Kind::FileSync:
            device_log::setActivity("file sync");
            file_sync::settings();
            break;
        case Kind::WifiMode: net_policy::setOnDemand(!net_policy::onDemand()); break;
        case Kind::DeviceLog: device_log::setLogging(!device_log::logging()); break;
        case Kind::EventLog: events::setLogging(!events::logging()); break;
        case Kind::MemReport: memreport::run(); break;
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
    device_log::setActivity("launcher");
    scan();
    draw();
}

}  // namespace

void app_setup() {
    clock_sync::begin();
    net_policy::begin();
    battery::begin();
    file_sync::begin();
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
    if (net_policy::tick() || net_policy::state() != s_wifiDrawn) drawWifi();
    if (file_sync::tick() || low_battery::takeRedraw()) {  // drawn over by a sync or the warning
        s_about = false;
        draw();
        return;
    }
    auto &kb = M5Cardputer.Keyboard;
    if (!(sys_input::keysForApp() && kb.isChange() && kb.isPressed())) {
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
    } else if (s_inSettings && (ks.del || ui::isEscape(ks) || kb.isKeyPressed('`'))) {
        leaveSettings();
    } else if (kb.isKeyPressed('u')) {
        device_log::setActivity("update");
        updater::checkNow(true);
        device_log::setActivity("launcher");
        draw();
    } else if (kb.isKeyPressed('b')) {
        s_battShowVolts = !s_battShowVolts;
        drawBattery();
    } else if (kb.isKeyPressed('w')) {
        device_log::setActivity("wifi setup");
        wifi_setup::settings();
        device_log::setActivity("launcher");
        draw();
    }
}
