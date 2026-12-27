// Home screen (ADR 0029): a grid of tiles, 3 columns, one more row for every
// 3 tiles. Favorites, All apps and Settings come first, then one tile per app
// category. Enter opens a tile's list; typing a letter or digit searches the
// apps; Alt + a tile's letter opens it. Settings holds the system items
// (updates, Wi-Fi, About, ...). Agents may restyle or extend this, but keep
// the system items reachable.
#include "app.h"

#include <M5Cardputer.h>
#include <SD.h>

#include <algorithm>
#include <string>
#include <vector>

#include "../runtime/lua_host.h"
#include "battery.h"
#include "device_log.h"
#include "clock_sync.h"
#include "events.h"
#include "file_sync.h"
#include "gps_assist.h"
#include "gps_lab.h"
#include "home_logic.h"
#include "low_battery.h"
#include "memreport.h"
#include "net_policy.h"
#include "sakura_files.h"
#include "sys_input.h"
#include "../system/app_sync.h"
#include "../system/config.h"
#include "../system/launcher_link.h"
#include "../system/secrets.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/updater.h"
#include "../system/wifi_setup.h"

namespace {

// ------------------------------------------------------------------ theme ---
// Black and golden yellow, the selected tile or row filled in yellow with black
// text. One table so a theme setting can swap it later (see the issue linked
// from ADR 0029).
struct Theme {
    uint16_t bg, bar, barLine, text, dim, accent, accentText, line, footer, altHint, icon,
        iconOff;
};
constexpr Theme kTheme = {
    TFT_BLACK,  // bg
    TFT_BLACK,  // bar
    0x3186,     // barLine: (48,48,48)
    TFT_WHITE,  // text
    0x6B6D,     // dim: (110,110,110), empty categories
    0xFE00,     // accent: (255,194,0) golden yellow
    TFT_BLACK,  // accentText
    0x3186,     // line: grid lines
    0x8410,     // footer: (130,130,130)
    TFT_LIGHTGREY,  // altHint: the color of the Alt key's legend
    TFT_WHITE,  // icon: title bar icons when on
    0x8410,     // iconOff: mid grey
};

constexpr int kTitleH = 20;
constexpr int kFootH  = 18;
constexpr int kRows   = 5;   // rows in a list
constexpr int kRowH   = 19;
constexpr int kListY  = kTitleH + 1;

enum class Kind { App, Settings, CheckUpdates, SyncApps, WiFi, WifiMode, Passphrase, FileSync, DeviceLog, EventLog, MemReport, About, RetrySd, Launcher };

struct Item {
    Kind kind;
    String title;
    String folder;  // for apps
};

struct AppInfo {
    String title, folder, category;
};

// What a tile opens.
enum class TileKind { Favorites, All, Settings, Category, RetrySd };

struct Tile {
    TileKind kind;
    String title;
    String category;  // for Category
    char key;         // Alt + this opens it (0: none)
    bool empty;       // a category with no apps: drawn dim
};

// The categories in tools/app_categories.txt, in the owner's tile order.
struct CategoryName {
    const char *id, *title;
};
constexpr CategoryName kCategories[] = {
    {"hardware", "Hardware"}, {"tools", "Tools"}, {"dev", "Dev"},
    {"games", "Games"}, {"media", "Media"}, {"other", "Other"},
};

enum class Screen { Grid, List, Search, About };

std::vector<AppInfo> s_apps;  // apps found on the SD card, sorted by title
bool s_sdOk = false;
std::vector<Tile> s_tiles;
Screen s_screen = Screen::Grid;
int s_tileSel   = 0;
bool s_altShown = false;  // grid drawn with the Alt letters

// The open list (a tile's apps, Settings, or search results).
std::vector<Item> s_items;
String s_listTitle;
int s_listTile    = -1;  // tile the list belongs to, -1 for search
int s_sel         = 0;
int s_scroll      = 0;
int s_recentCount = 0;   // Favorites list: this many recent rows come first
String s_query;          // search text

// Saved on the card (sakura_files.h), one app folder per line.
const char *kFavoritesFile = "/files_sakura/configs/favorites.txt";
const char *kRecentFile    = "/files_sakura/configs/recent.txt";
std::vector<std::string> s_favorites, s_recent;

// About screen: full versions of the firmware, the app bundle and each app.
int s_aboutScroll = 0;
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
constexpr uint32_t kBattDrawMs = 10000;
constexpr int kBattX           = 240 - 20 - 4;  // the 20x20 square
uint32_t s_battDrawn   = 0;
uint32_t s_battVersion = 0;

// The battery outline or fill: a 5x2 cap on a 11x16 body, corners cut, all
// inside the square with a 1 px margin top and bottom.
void drawBatteryShape(int x, int y, uint16_t color, bool filled) {
    auto &D = M5Cardputer.Display;
    D.fillRect(x + 3, y + 1, 5, 2, color);
    if (filled) D.fillRect(x, y + 3, 11, 16, color);
    else D.drawRect(x, y + 3, 11, 16, color);
    D.drawPixel(x, y + 3, kTheme.bar);
    D.drawPixel(x + 10, y + 3, kTheme.bar);
    D.drawPixel(x, y + 18, kTheme.bar);
    D.drawPixel(x + 10, y + 18, kTheme.bar);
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
            D.fillTriangle(x + 13, ty, x + 19, ty, x + 16, ty + 3, kTheme.icon);
        }
    }
}

void drawBattery() {
    auto &D = M5Cardputer.Display;
    D.fillRect(kBattX, 0, D.width() - kBattX, kTitleH - 1, kTheme.bar);
    s_battDrawn       = millis();
    battery::State st = battery::state();
    s_battVersion     = st.version;

    const int x = kBattX, y = 0;
    if (st.noBatt) {
        drawBatteryShape(x, y, TFT_DARKGREY, false);
        D.drawLine(x + 2, y + 7, x + 8, y + 13, TFT_RED);
        D.drawLine(x + 8, y + 7, x + 2, y + 13, TFT_RED);
    } else if (st.mv <= 0) {
        drawBatteryShape(x, y, TFT_DARKGREY, false);
        drawBatteryLetter(x, y, "?", TFT_LIGHTGREY, kTheme.bar);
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
    D.setFont(&fonts::Font2);  // what the rest of the home screen uses
    D.setTextDatum(top_left);
}

// ------------------------------------------------------------------ wi-fi ---
// The usual Wi-Fi fan, right next to the battery: a dot and three arcs
// opening upward.
//   white: connected   white dot, grey arcs: connecting   grey: off
// (net_policy.h decides when Wi-Fi is on.)
constexpr int kWifiW = 17;
constexpr int kWifiX = kBattX - 6 - kWifiW;
net_policy::State s_wifiDrawn = net_policy::State::Off;

void drawWifi() {
    auto &D = M5Cardputer.Display;
    D.fillRect(kWifiX, 0, kWifiW, kTitleH - 1, kTheme.bar);
    s_wifiDrawn = net_policy::state();
    bool on     = s_wifiDrawn == net_policy::State::Connected;
    bool trying = s_wifiDrawn == net_policy::State::Connecting;
    uint16_t arcs = on ? kTheme.icon : kTheme.iconOff;
    uint16_t dot  = on || trying ? kTheme.icon : kTheme.iconOff;
    const int cx = kWifiX + kWifiW / 2, cy = 16;
    D.fillCircle(cx, cy, 1, dot);
    for (int i = 0; i < 3; i++) {
        int r = 4 + i * 4;  // 4-5, 8-9, 12-13 px
        D.fillArc(cx, cy, r + 1, r, 225, 315, arcs);
    }
}

// ----------------------------------------------------------------- frame ---
// Title bar (text at the left, Wi-Fi and battery at the right) and footer.
void drawFrame(const String &title) {
    auto &D = M5Cardputer.Display;
    D.fillScreen(kTheme.bg);
    D.fillRect(0, 0, D.width(), kTitleH - 1, kTheme.bar);
    D.drawFastHLine(0, kTitleH - 1, D.width(), kTheme.barLine);
    D.setFont(&fonts::Font2);
    D.setTextDatum(top_left);
    if (title.length()) {
        D.setTextColor(kTheme.text, kTheme.bar);
        D.drawString(title, 4, 2);
    }
    drawWifi();
    drawBattery();
}

void drawFooter(const String &text, uint16_t color = kTheme.footer) {
    auto &D = M5Cardputer.Display;
    int y   = D.height() - kFootH;
    D.fillRect(0, y, D.width(), kFootH, kTheme.bg);
    D.setFont(&fonts::Font2);
    D.setTextDatum(top_left);
    D.setTextColor(color, kTheme.bg);
    D.drawString(text, 4, y + 1);
}

// ------------------------------------------------------------- app files ---
// The first comment lines of a plain-source app copied by hand
// ("-- Title", "-- version: 0.1", "-- category: games", "-- network: ..."):
// the value after "<field>:", lowercased, or "" if there is none.
String headerField(const String &folder, const char *field) {
    File f = SD.open(String(storage::kAppsRel) + "/" + folder + "/main.lua", FILE_READ);
    if (!f) return "";
    String out;
    size_t n = strlen(field);
    for (int i = 0; i < 10 && f.available(); i++) {
        String t = f.readStringUntil('\n');
        t.trim();
        if (!t.startsWith("--")) break;
        while (t.startsWith("-")) t.remove(0, 1);
        t.trim();
        String low = t;
        low.toLowerCase();
        if (low.startsWith(field)) {
            low.remove(0, n);
            low.trim();
            if (low.startsWith(":")) low.remove(0, 1);
            low.trim();
            out = low;
            break;
        }
    }
    f.close();
    return out;
}

// One line of a file the packer writes next to the app (tools/pack_apps.py),
// trimmed, or "".
String packedField(const String &folder, const char *file) {
    File f = SD.open(String(storage::kAppsRel) + "/" + folder + "/" + file, FILE_READ);
    if (!f) return "";
    String t = f.readStringUntil('\n');
    f.close();
    t.trim();
    return t;
}

// What the app declared it needs from the network: network.txt (written by
// tools/pack_apps.py from its "-- network:" line), or for a plain-source app
// copied by hand, that line in main.lua itself. None if neither says.
memory_policy::Network readNetwork(const String &folder) {
    String t = packedField(folder, "network.txt");
    if (!t.length()) t = headerField(folder, "network");
    if (!t.length()) return memory_policy::Network::None;
    return memory_policy::parseNetwork(t.c_str());
}

String readTitle(const String &folder) {
    String t = packedField(folder, "title.txt");
    if (t.length()) return t;
    // Plain-source app copied onto the card by hand: use its first comment line.
    File f = SD.open(String(storage::kAppsRel) + "/" + folder + "/main.lua", FILE_READ);
    if (f) {
        t = f.readStringUntil('\n');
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

// category.txt (ADR 0016), or the header line of a hand-copied app. Anything
// unknown goes under "other".
String readCategory(const String &folder) {
    String c = packedField(folder, "category.txt");
    if (!c.length()) c = headerField(folder, "category");
    c.toLowerCase();
    for (auto &k : kCategories)
        if (c == k.id) return c;
    return "other";
}

// ----------------------------------------------------- favorites, recent ---
std::vector<std::string> loadList(const char *path) {
    std::vector<std::string> out;
    if (!s_sdOk) return out;
    File f = SD.open(path, FILE_READ);
    if (!f) return out;
    while (f.available()) {
        String t = f.readStringUntil('\n');
        t.trim();
        if (t.length()) out.push_back(t.c_str());
    }
    f.close();
    return out;
}

void saveList(const char *path, const std::vector<std::string> &list) {
    if (!s_sdOk) return;
    SD.mkdir(sakura_files::kRoot);
    SD.mkdir(sakura_files::kConfigs);
    File f = SD.open(path, FILE_WRITE);
    if (!f) return;
    for (auto &s : list) f.println(s.c_str());
    f.close();
}

bool isFavorite(const String &folder) {
    return std::find(s_favorites.begin(), s_favorites.end(), folder.c_str()) != s_favorites.end();
}

const AppInfo *findApp(const std::string &folder) {
    for (auto &a : s_apps)
        if (folder == a.folder.c_str()) return &a;
    return nullptr;
}

// ------------------------------------------------------------------- scan ---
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
                    s_apps.push_back({readTitle(name), name, readCategory(name)});
                }
            }
            dir.close();
        }
        std::sort(s_apps.begin(), s_apps.end(),
                  [](const AppInfo &a, const AppInfo &b) { return a.title.compareTo(b.title) < 0; });
    }
    s_favorites = loadList(kFavoritesFile);
    s_recent    = loadList(kRecentFile);
}

void buildTiles() {
    s_tiles.clear();
    s_tiles.push_back({TileKind::Favorites, "Favorites", "", 0, false});
    s_tiles.push_back({TileKind::All, "All apps", "", 0, s_apps.empty()});
    s_tiles.push_back({TileKind::Settings, "Settings", "", 0, false});
    for (auto &c : kCategories) {
        bool empty = std::none_of(s_apps.begin(), s_apps.end(),
                                  [&](const AppInfo &a) { return a.category == c.id; });
        s_tiles.push_back({TileKind::Category, c.title, c.id, 0, empty});
    }
    if (!s_sdOk) s_tiles.push_back({TileKind::RetrySd, "Retry SD", "", 0, false});
    std::vector<std::string> titles;
    for (auto &t : s_tiles) titles.push_back(t.title.c_str());
    std::vector<char> keys = home::hotkeys(titles);
    for (size_t i = 0; i < s_tiles.size(); i++) s_tiles[i].key = keys[i];
    s_tileSel = constrain(s_tileSel, 0, (int)s_tiles.size() - 1);
}

void scan() {
    scanApps();
    buildTiles();
}

// ------------------------------------------------------------------- grid ---
void drawGrid() {
    auto &D = M5Cardputer.Display;
    drawFrame("");
    const int n = s_tiles.size(), rows = home::rowsFor(n);
    const int top = kTitleH, bot = D.height() - kFootH, W = D.width();
    auto cellX = [&](int c) { return c * W / home::kCols; };
    auto cellY = [&](int r) { return top + r * (bot - top) / rows; };
    D.setFont(&fonts::Font2);
    D.setTextDatum(middle_center);
    for (int i = 0; i < n; i++) {
        const Tile &t = s_tiles[i];
        int r = i / home::kCols, c = i % home::kCols;
        int x0 = cellX(c), x1 = cellX(c + 1) - 1, y0 = cellY(r), y1 = cellY(r + 1) - 1;
        bool sel = i == s_tileSel;
        // Lines sit on the right and bottom edge of each cell; the fill stays inside them.
        int fx1 = c < home::kCols - 1 ? x1 - 1 : x1;
        uint16_t bg = sel ? kTheme.accent : kTheme.bg;
        if (sel) D.fillRect(x0, y0, fx1 - x0 + 1, y1 - y0, bg);
        uint16_t fg = sel ? kTheme.accentText : t.empty ? kTheme.dim : kTheme.text;
        D.setTextColor(fg, bg);
        D.drawString(t.title, (x0 + fx1 + 1) / 2, (y0 + y1) / 2 + 1);
        if (s_altShown && t.key) {
            char k[2] = {(char)toupper(t.key), 0};
            D.setFont(&fonts::Font0);
            D.setTextDatum(top_right);
            D.setTextColor(sel ? kTheme.accentText : kTheme.altHint, bg);
            D.drawString(k, fx1 - 2, y0 + 3);
            D.setFont(&fonts::Font2);
            D.setTextDatum(middle_center);
        }
    }
    // The whole grid, including around the empty cells of a short last row.
    for (int c = 1; c < home::kCols; c++) D.drawFastVLine(cellX(c) - 1, top, bot - top, kTheme.line);
    for (int r = 1; r <= rows; r++) D.drawFastHLine(0, cellY(r) - 1, W, kTheme.line);
    D.setTextDatum(top_left);
    if (s_altShown) drawFooter("Alt + letter: open", kTheme.altHint);
    else drawFooter("type to search");
}

// ------------------------------------------------------------------- list ---
void drawList() {
    auto &D = M5Cardputer.Display;
    drawFrame(s_screen == Screen::Search ? "Search: " + s_query + "_" : s_listTitle);
    if (s_sel < s_scroll) s_scroll = s_sel;
    if (s_sel >= s_scroll + kRows) s_scroll = s_sel - kRows + 1;
    D.setFont(&fonts::Font2);
    D.setTextDatum(top_left);
    if (s_items.empty()) {
        D.setTextColor(kTheme.dim, kTheme.bg);
        const char *msg = s_screen == Screen::Search          ? "No app matches"
                        : s_listTile >= 0 &&
                                  s_tiles[s_listTile].kind == TileKind::Favorites
                            ? "Tab in any app list adds one"
                            : "No apps here yet";
        D.drawString(msg, 8, kListY + 2);
    }
    for (int r = 0; r < kRows; r++) {
        int i = s_scroll + r;
        if (i >= (int)s_items.size()) break;
        int y         = kListY + r * kRowH;
        bool selected = i == s_sel;
        uint16_t bg   = selected ? kTheme.accent : kTheme.bg;
        D.fillRect(0, y, D.width(), kRowH, bg);
        D.setTextColor(selected ? kTheme.accentText : kTheme.text, bg);
        D.drawString(s_items[i].title, 8, y + 2);
        if (s_items[i].kind == Kind::App && isFavorite(s_items[i].folder)) {
            // A small star at the right end marks a favorite.
            uint16_t sc = selected ? kTheme.accentText : kTheme.accent;
            int cx = D.width() - 12, cy = y + kRowH / 2;
            D.fillTriangle(cx - 5, cy - 1, cx + 5, cy - 1, cx, cy + 2, sc);
            D.fillTriangle(cx, cy - 5, cx - 3, cy + 4, cx + 1, cy + 1, sc);
            D.fillTriangle(cx, cy - 5, cx + 3, cy + 4, cx - 1, cy + 1, sc);
        }
        // Favorites list: a line between the recent apps and the favorites.
        if (s_recentCount > 0 && i == s_recentCount && !selected)
            D.drawFastHLine(8, y, D.width() - 16, kTheme.line);
    }
    bool apps = std::any_of(s_items.begin(), s_items.end(),
                            [](const Item &it) { return it.kind == Kind::App; });
    if (apps || s_screen == Screen::Search) drawFooter("Tab favorite   Esc back");
    else drawFooter(";/. move   Esc back");
}

void addApp(const AppInfo &a) { s_items.push_back({Kind::App, a.title, a.folder}); }

void buildSettings() {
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
}

// Fills s_items for the open list (keeps the selection where it can).
void buildList() {
    s_items.clear();
    s_recentCount = 0;
    if (s_screen == Screen::Search) {
        for (auto &a : s_apps)
            if (home::matches(a.title.c_str(), s_query.c_str())) addApp(a);
    } else if (s_listTile >= 0) {
        const Tile &t = s_tiles[s_listTile];
        switch (t.kind) {
            case TileKind::Favorites:
                for (auto &f : s_recent)
                    if (const AppInfo *a = findApp(f)) addApp(*a);
                s_recentCount = s_items.size();
                for (auto &a : s_apps)
                    if (isFavorite(a.folder)) addApp(a);
                if ((int)s_items.size() == s_recentCount) s_recentCount = 0;  // no line under nothing
                break;
            case TileKind::All:
                for (auto &a : s_apps) addApp(a);
                break;
            case TileKind::Category:
                for (auto &a : s_apps)
                    if (a.category == t.category) addApp(a);
                break;
            case TileKind::Settings: buildSettings(); break;
            case TileKind::RetrySd: break;
        }
    }
    s_sel = s_items.empty() ? 0 : constrain(s_sel, 0, (int)s_items.size() - 1);
}

// ------------------------------------------------------------------ about ---
void drawAbout() {
    auto &D = M5Cardputer.Display;
    drawFrame("About");
    int n = s_aboutRows.size();
    s_aboutScroll = constrain(s_aboutScroll, 0, max(0, n - kRows));
    D.setFont(&fonts::Font2);
    for (int r = 0; r < kRows; r++) {
        int i = s_aboutScroll + r;
        if (i >= n) break;
        int y = kListY + r * kRowH;
        D.setTextDatum(top_left);
        D.setTextColor(kTheme.footer, kTheme.bg);
        D.drawString(s_aboutRows[i].first, 8, y + 2);
        D.setTextColor(kTheme.text, kTheme.bg);
        D.setTextDatum(top_right);
        D.drawString(s_aboutRows[i].second, D.width() - 6, y + 2);
    }
    D.setTextDatum(top_left);
    drawFooter(n > kRows ? ";/. scroll   other key: back" : "Any key: back");
}

void openAbout() {
    s_aboutRows.clear();
    s_aboutRows.push_back({"Firmware", FW_VERSION_NAME});
    String bundle = app_sync::installedName();
    s_aboutRows.push_back({"App bundle", bundle.length() ? bundle : String("-")});
    for (auto &a : s_apps) {
        String v = app_sync::appVersion(a.folder);
        s_aboutRows.push_back({a.title, v.length() ? v : String("-")});
    }
    s_screen      = Screen::About;
    s_aboutScroll = 0;
    drawAbout();
}

// --------------------------------------------------------------- screens ---
void draw() {
    switch (s_screen) {
        case Screen::Grid: drawGrid(); break;
        case Screen::List:
        case Screen::Search: drawList(); break;
        case Screen::About: drawAbout(); break;
    }
}

void toGrid() {
    s_screen   = Screen::Grid;
    s_query    = "";
    s_listTile = -1;
    draw();
}

void openTile(int i) {
    s_tileSel     = i;
    const Tile &t = s_tiles[i];
    if (t.kind == TileKind::RetrySd) {
        scan();
        draw();
        return;
    }
    s_screen    = Screen::List;
    s_listTile  = i;
    s_listTitle = t.title;
    s_sel       = 0;
    s_scroll    = 0;
    buildList();
    draw();
}

void startSearch(const String &query) {
    s_screen   = Screen::Search;
    s_listTile = -1;
    s_query    = query;
    s_sel      = 0;
    s_scroll   = 0;
    buildList();
    draw();
}

void forgetKeys();

void open(const Item &item) {
    switch (item.kind) {
        case Kind::App: {
            home::pushRecent(s_recent, item.folder.c_str());
            saveList(kRecentFile, s_recent);
            memory_policy::Network need = readNetwork(item.folder);
            gps_assist::beforeApp(item.folder);  // while there is Wi-Fi and memory for it
            net_policy::beforeApp(need);
            device_log::setActivity(("app:" + item.folder).c_str(),
                                    app_sync::appVersion(item.folder).c_str());
            lua_host::run(item.folder, need);
            ui::begin();  // apps may change fonts and colors
            net_policy::afterApp();
            break;
        }
        case Kind::Settings: break;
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
    forgetKeys();
    scan();  // an app or a sync may have changed the apps
    if (s_listTile >= (int)s_tiles.size()) s_listTile = -1;
    if (s_screen != Screen::Search && s_listTile < 0) s_screen = Screen::Grid;
    if (s_screen != Screen::Grid) buildList();
    draw();
}

// What happened on the keyboard since the last reading: keys that just went
// down (a held key or a release is not a press), plus the modifiers held now.
struct Keys {
    std::vector<char> typed;  // printable keys that just went down
    bool up = false, down = false, left = false, right = false;
    bool enter = false, tab = false, del = false, esc = false;
    bool alt = false, fn = false, ctrl = false, opt = false;  // held

    bool hasChar(char c) const { return std::find(typed.begin(), typed.end(), c) != typed.end(); }
    char first() const { return typed.empty() ? 0 : typed[0]; }
    bool any() const {
        return !typed.empty() || up || down || left || right || enter || tab || del || esc;
    }
};

Keyboard_Class::KeysState s_lastKeys;  // the previous reading

Keys readKeys(const Keyboard_Class::KeysState &ks) {
    const auto &p = s_lastKeys;
    Keys k;
    k.typed = home::newlyPressed(p.word, ks.word);
    k.up    = ks.up && !p.up;
    k.down  = ks.down && !p.down;
    k.left  = ks.left && !p.left;
    k.right = ks.right && !p.right;
    k.enter = ks.enter && !p.enter;
    k.tab   = ks.tab && !p.tab;
    k.del   = (ks.del || ks.backspace) && !(p.del || p.backspace);
    k.esc   = ui::isEscape(ks) && !ui::isEscape(p);
    k.alt   = ks.alt;
    k.fn    = ks.fn;
    k.ctrl  = ks.ctrl;
    k.opt   = ks.opt;
    s_lastKeys = ks;
    return k;
}

// After a screen that read the keyboard itself (an app, Wi-Fi setup...):
// whatever is still held then is not a new press here.
void forgetKeys() { s_lastKeys = M5Cardputer.Keyboard.keysState(); }

// Esc: Fn + ` (the key's Esc legend), or ` alone. Del only erases in search.
bool backKey(const Keys &k) { return k.esc || k.hasChar('`'); }

void gridKeys(const Keys &k) {
    int n  = s_tiles.size();
    char c = k.first();
    if (k.alt) {
        char l = (char)tolower(c);
        for (int i = 0; i < n; i++) {
            if (l && s_tiles[i].key == l) {
                s_altShown = false;
                openTile(i);
                return;
            }
        }
        return;
    }
    int before = s_tileSel;
    if (k.up || k.hasChar(';')) s_tileSel = home::move(s_tileSel, n, home::Dir::Up);
    else if (k.down || k.hasChar('.')) s_tileSel = home::move(s_tileSel, n, home::Dir::Down);
    else if (k.left || k.hasChar(',')) s_tileSel = home::move(s_tileSel, n, home::Dir::Left);
    else if (k.right || k.hasChar('/')) s_tileSel = home::move(s_tileSel, n, home::Dir::Right);
    else if (k.enter) openTile(s_tileSel);
    else if (!k.fn && !k.ctrl && !k.opt && home::startsSearch(c)) {
        String q;
        for (char t : k.typed)  // keys that went down together all count
            if (home::typesInSearch(t, q.length())) q += t;
        startSearch(q);
    }
    if (s_screen == Screen::Grid && s_tileSel != before) drawGrid();
}

void listKeys(const Keys &k) {
    int n       = s_items.size();
    bool search = s_screen == Screen::Search;
    if (k.up || k.hasChar(';')) {
        if (n) s_sel = (s_sel + n - 1) % n;
        draw();
    } else if (k.down || k.hasChar('.')) {
        if (n) s_sel = (s_sel + 1) % n;
        draw();
    } else if (k.enter) {
        if (n) open(s_items[s_sel]);
    } else if (k.tab) {
        if (n && s_items[s_sel].kind == Kind::App) {
            home::toggle(s_favorites, s_items[s_sel].folder.c_str());
            saveList(kFavoritesFile, s_favorites);
            buildList();  // the Favorites list itself changes
            draw();
        }
    } else if (search && k.del) {
        s_query.remove(s_query.length() - 1);
        if (!s_query.length()) {
            toGrid();
            return;
        }
        s_sel = 0;
        buildList();
        draw();
    } else if (backKey(k)) {
        toGrid();
    } else if (search && !k.fn && !k.ctrl && !k.alt && !k.opt) {
        size_t before = s_query.length();
        for (char c : k.typed)
            if (home::typesInSearch(c, s_query.length())) s_query += c;
        if (s_query.length() != before) {
            s_sel = 0;
            buildList();
            draw();
        }
    }
}

void aboutKeys(const Keys &k) {
    int maxScroll = max(0, (int)s_aboutRows.size() - kRows);
    if (k.up || k.hasChar(';')) {
        if (s_aboutScroll > 0) s_aboutScroll--;
        drawAbout();
    } else if (k.down || k.hasChar('.')) {
        if (s_aboutScroll < maxScroll) s_aboutScroll++;
        drawAbout();
    } else {
        s_screen = Screen::List;  // back to Settings
        draw();
    }
}

}  // namespace

void app_setup() {
    clock_sync::begin();
    net_policy::begin();
    battery::begin();
    file_sync::begin();
    gps_assist::begin();
    gps_lab::limitAtStart();  // in the background: the GPS on a plugged-in LoRa cap (ADR 0039)
    scan();
    draw();
}

void app_redraw() {
    if (s_screen == Screen::About) s_screen = Screen::List;
    scan();  // an app sync may have added apps
    if (s_screen != Screen::Grid) buildList();
    draw();
}

void app_loop() {
    gps_lab::tick();
    if (battery::state().version != s_battVersion || millis() - s_battDrawn >= kBattDrawMs) {
        drawBattery();
    }
    if (net_policy::tick() || net_policy::state() != s_wifiDrawn) drawWifi();
    if (file_sync::tick() || low_battery::takeRedraw()) {  // drawn over by a sync or the warning
        draw();
        return;
    }
    auto &kb = M5Cardputer.Keyboard;
    if (!(sys_input::keysForApp() && kb.isChange())) {
        delay(5);
        return;
    }
    Keys k = readKeys(kb.keysState());
    // Holding Alt on the grid shows each tile's letter; letting go hides them.
    if (s_screen == Screen::Grid && k.alt != s_altShown) {
        s_altShown = k.alt;
        drawGrid();
    }
    if (!k.any()) return;  // a release, or a modifier alone
    switch (s_screen) {
        case Screen::Grid: gridKeys(k); break;
        case Screen::List:
        case Screen::Search: listKeys(k); break;
        case Screen::About: aboutKeys(k); break;
    }
}
