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
    ui::screen("Apps   fw v" + String(FW_VERSION) + "  apps v" + String(app_sync::installedVersion()));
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
    ui::footer(";/. move   Enter open   Fn+` exits apps");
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
    } else if (kb.isKeyPressed('w')) {
        wifi_setup::reconfigure();
        draw();
    }
}
