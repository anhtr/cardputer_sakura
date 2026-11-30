#include "updater.h"

#include <Arduino.h>
#include <M5Cardputer.h>

#include "app_sync.h"
#include "boot_guard.h"
#include "config.h"
#include "github.h"
#include "launcher_link.h"
#include "storage.h"
#include "ui.h"
#include "wifi_setup.h"

namespace updater {

namespace {

uint32_t s_nextCheckMs = 0;  // 0 = run on the first tick
bool s_waiting         = false;  // a due check is waiting for Wi-Fi
uint32_t s_waitStartMs = 0;

bool due() { return s_nextCheckMs == 0 || (int32_t)(millis() - s_nextCheckMs) >= 0; }

void scheduleIn(uint32_t ms) {
    s_nextCheckMs = millis() + ms;
    if (s_nextCheckMs == 0) s_nextCheckMs = 1;
}

// The full name of a release's firmware ("0.2.261129001"), or its build code
// for releases made before version names existed.
String fwName(const github::Manifest &m) {
    return m.fwName.length() ? m.fwName : String(m.fw);
}

// "From" and "to" lines of the update screens. Full names: the short
// MAJOR.MINOR is often the same on both sides of an update.
void showFromTo(const String &to) {
    ui::line(0, "From " + String(FW_VERSION_NAME), TFT_YELLOW);
    ui::line(1, "To   " + to, TFT_YELLOW);
}

bool install(long version, const String &name) {
    ui::screen("Updating to " + name);
    ui::line(0, "Downloading...");
    ui::footer("Do not power off");

    NetworkClientSecure client;
    HTTPClient http;
    if (!github::begin(http, client, github::assetUrl(cfg::kFirmwareAsset))) return false;
    int code = http.GET();
    if (code != HTTP_CODE_OK) {
        ui::line(1, "Download failed: HTTP " + String(code), TFT_RED);
        http.end();
        delay(2500);
        return false;
    }

    // The download goes to the SD card; the launcher checks and installs it
    // (launcher_link.h). This firmware never writes its own app slot.
    int total = http.getSize();
    if (!launcher_link::stageBegin(total > 0 ? (size_t)total : 0)) {
        ui::line(1, "SD card missing or full", TFT_RED);
        http.end();
        delay(2500);
        return false;
    }

    NetworkClient *stream = http.getStreamPtr();
    static uint8_t buf[4096];
    size_t written      = 0;
    int lastPct         = -1;
    uint32_t lastDataMs = millis();
    bool writeFailed    = false;
    while (total <= 0 || written < (size_t)total) {
        size_t avail = stream->available();
        if (!avail) {
            if (!stream->connected()) break;            // server closed, nothing left
            if (millis() - lastDataMs > 20000) break;  // stalled
            delay(5);
            continue;
        }
        int n = stream->readBytes(buf, min(avail, sizeof(buf)));
        if (n <= 0) continue;
        lastDataMs = millis();
        if (!launcher_link::stageWrite(buf, n)) {
            writeFailed = true;
            break;
        }
        written += n;
        if (total > 0) {
            int pct = written * 100 / total;
            if (pct != lastPct) {
                ui::progress(pct);
                ui::line(1, String(written / 1024) + " / " + String(total / 1024) + " KB");
                lastPct = pct;
            }
        }
    }
    http.end();

    // GitHub always sends the size, so a download of unknown length is an error.
    bool complete = total > 0 && written == (size_t)total;
    // The launcher checks the image (chip, size, SHA-256) before it erases anything.
    if (!complete || writeFailed || !launcher_link::stageFinish((uint32_t)version, name)) {
        launcher_link::stageAbort();
        ui::line(2, "Download failed", TFT_RED);
        delay(3000);
        return false;
    }
    String blocker = launcher_link::handoffBlocker();
    if (blocker.length()) {
        ui::line(2, blocker, TFT_YELLOW);
        ui::line(3, "Power off and on to install", TFT_YELLOW);
        ui::waitForKey(10000);
        return false;
    }
    ui::line(2, "Done. Launcher installs it...", TFT_GREEN);
    delay(800);
    launcher_link::returnToLauncher(false);
}

// Shows the countdown. Returns true to install, false if a key was pressed.
bool countdown(const String &name) {
    ui::screen("Update available");
    showFromTo(name);
    ui::footer("Any key = not now");
    for (int s = cfg::kAutoInstallCountdownS; s > 0; s--) {
        ui::line(3, "Installing in " + String(s) + "s");
        if (ui::waitForKey(1000)) return false;
    }
    return true;
}

bool askYesNo(const String &name) {
    ui::screen("Update available");
    showFromTo(name);
    ui::line(3, "Install now?");
    ui::footer("Enter=yes  other key=no");
    while (true) {
        if (ui::pollKey()) {
            return M5Cardputer.Keyboard.keysState().enter;
        }
        delay(10);
    }
}

void show(const String &msg, uint16_t color) {
    ui::screen("Updates");
    ui::line(0, "Firmware " + String(FW_VERSION_NAME));
    ui::line(1, "Apps     " + app_sync::installedName());
    ui::line(3, msg, color);
    ui::footer("Any key to continue");
    ui::waitForKey(5000);
}

// Sync apps if the release has a newer bundle. Returns true if it drew.
bool maybeSyncApps(const github::Manifest &m, bool force) {
    if (m.apps < 0 || !storage::mount()) return false;
    if (!force && (uint32_t)m.apps <= app_sync::installedVersion()) return false;
    app_sync::sync((uint32_t)m.apps, m.appsName);
    return true;
}

Result run(bool interactive, bool *drew) {
    if (!github::hasRepo()) {
        if (interactive) show("No GitHub repo built in", TFT_RED);
        return Result::NoRepo;
    }
    if (!wifi_setup::isConnected()) {
        *drew = true;  // reconnecting shows a screen
        if (!wifi_setup::connect(interactive)) {
            if (interactive) show("No Wi-Fi", TFT_RED);
            return Result::NoWifi;
        }
    }
    if (interactive) {
        ui::screen("Updates");
        ui::line(0, "Checking GitHub...");
    }
    github::Manifest m;
    if (!github::fetchManifest(m)) {
        if (interactive) show("Could not reach GitHub", TFT_RED);
        return Result::Failed;
    }

    // Apps first: they are quick and never need a reboot.
    if (maybeSyncApps(m, false)) *drew = true;

    long latest = m.fw;
    if (latest <= (long)FW_VERSION) {
        if (interactive) show("Up to date", TFT_GREEN);
        return Result::UpToDate;
    }
    if (!interactive && (uint32_t)latest == boot_guard::badVersion()) {
        return Result::SkippedBad;  // wait for a fixed release
    }
    *drew   = true;
    bool go = interactive ? askYesNo(fwName(m)) : countdown(fwName(m));
    if (!go) return Result::Postponed;
    install(latest, fwName(m));  // only returns on failure
    return Result::Failed;
}

}  // namespace

bool tick() {
    if (boot_guard::isPendingVerify()) return false;  // let a new build prove itself first
    if (!due()) return false;
    if (github::hasRepo() && !wifi_setup::isConnected()) {
        // Wait for Wi-Fi in the background; no screen, the home screen keeps running.
        if (!s_waiting) {
            s_waiting     = true;
            s_waitStartMs = millis();
            if (!wifi_setup::start()) {  // no saved network: nothing to wait for
                s_waiting = false;
                scheduleIn(cfg::kUpdateRetryMs);
                return false;
            }
        }
        // Wi-Fi was turned off meanwhile (an app that needs none ran): start
        // it again and give it the full wait.
        if (!wifi_setup::isOn()) {
            wifi_setup::start();
            s_waitStartMs = millis();
            return false;
        }
        if (millis() - s_waitStartMs < cfg::kUpdateWifiWaitMs) return false;
        s_waiting = false;
        scheduleIn(cfg::kUpdateRetryMs);
        return false;
    }
    s_waiting = false;
    scheduleIn(cfg::kUpdateCheckIntervalMs);
    bool drew = false;
    run(false, &drew);
    return drew;
}

bool wantsWifi() { return github::hasRepo() && due(); }

Result checkNow(bool interactive) {
    bool drew = false;
    return run(interactive, &drew);
}

bool syncAppsNow() {
    if (!wifi_setup::connect(true)) return false;
    github::Manifest m;
    if (!github::fetchManifest(m)) {
        show("Could not reach GitHub", TFT_RED);
        return false;
    }
    if (!storage::mount()) {
        show("No SD card", TFT_RED);
        return false;
    }
    bool ok = m.apps >= 0 && app_sync::sync((uint32_t)m.apps, m.appsName);
    show(ok ? String("Apps synced") : String("App sync failed"), ok ? TFT_GREEN : TFT_RED);
    return ok;
}

}  // namespace updater
