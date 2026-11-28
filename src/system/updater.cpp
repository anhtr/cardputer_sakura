#include "updater.h"

#include <Arduino.h>
#include <HTTPClient.h>
#include <M5Cardputer.h>
#include <NetworkClientSecure.h>
#include <Update.h>
#include <WiFi.h>

#include "boot_guard.h"
#include "config.h"
#include "ui.h"
#include "wifi_setup.h"

namespace updater {

namespace {

uint32_t s_nextCheckMs = 0;  // 0 = run on the first tick

String assetUrl(const char *asset) {
    // "latest/download" always points at the newest non-prerelease release,
    // so no GitHub API call (and no API rate limit) is needed.
    return String("https://github.com/") + FW_REPO + "/releases/latest/download/" + asset;
}

void prepare(HTTPClient &http, NetworkClientSecure &client) {
    client.useBuiltinCACertBundle();  // real TLS verification, Mozilla root store
    http.setFollowRedirects(HTTPC_FORCE_FOLLOW_REDIRECTS);  // github.com -> asset CDN
    http.setUserAgent(String("cardputer-fw/") + FW_VERSION);
    http.setTimeout(20000);
}

// Returns the newest released version number, or -1 on error.
long fetchLatestVersion() {
    NetworkClientSecure client;
    HTTPClient http;
    prepare(http, client);
    if (!http.begin(client, assetUrl(cfg::kVersionAsset))) return -1;
    int code = http.GET();
    long v   = -1;
    if (code == HTTP_CODE_OK) {
        String body = http.getString();
        body.trim();
        if (body.length() && isDigit(body[0])) v = body.toInt();
    } else {
        Serial.printf("[updater] version check HTTP %d\n", code);
    }
    http.end();
    return v;
}

bool install(long version) {
    ui::screen("Updating to v" + String(version));
    ui::line(0, "Downloading...");
    ui::footer("Do not power off");

    NetworkClientSecure client;
    HTTPClient http;
    prepare(http, client);
    if (!http.begin(client, assetUrl(cfg::kFirmwareAsset))) return false;
    int code = http.GET();
    if (code != HTTP_CODE_OK) {
        ui::line(1, "Download failed: HTTP " + String(code), TFT_RED);
        http.end();
        delay(2500);
        return false;
    }

    int total = http.getSize();
    if (!Update.begin(total > 0 ? (size_t)total : UPDATE_SIZE_UNKNOWN, U_FLASH)) {
        ui::line(1, String("Flash error: ") + Update.errorString(), TFT_RED);
        http.end();
        delay(2500);
        return false;
    }

    NetworkClient *stream = http.getStreamPtr();
    static uint8_t buf[4096];
    size_t written       = 0;
    int lastPct          = -1;
    uint32_t lastDataMs  = millis();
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
        if (Update.write(buf, n) != (size_t)n) break;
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

    // Update.end() also checks the image header and its built-in SHA-256.
    bool complete = total <= 0 || written == (size_t)total;
    if (!complete || !Update.end(complete && total <= 0)) {
        if (Update.isRunning()) Update.abort();
        ui::line(2, String("Update failed: ") + Update.errorString(), TFT_RED);
        delay(3000);
        return false;
    }

    boot_guard::noteAttempt((uint32_t)version);
    ui::line(2, "Done. Restarting...", TFT_GREEN);
    delay(800);
    ESP.restart();
    return true;  // not reached
}

// Shows the countdown. Returns true to install, false if a key was pressed.
bool countdown(long version) {
    ui::screen("Update available");
    ui::line(0, "v" + String(FW_VERSION) + "  ->  v" + String(version), TFT_YELLOW);
    ui::footer("Any key = not now");
    for (int s = cfg::kAutoInstallCountdownS; s > 0; s--) {
        ui::line(2, "Installing in " + String(s) + "s");
        if (ui::waitForKey(1000)) return false;
    }
    return true;
}

bool askYesNo(long version) {
    ui::screen("Update available");
    ui::line(0, "v" + String(FW_VERSION) + "  ->  v" + String(version), TFT_YELLOW);
    ui::line(2, "Install now?");
    ui::footer("Enter = yes, any other key = no");
    while (true) {
        M5Cardputer.update();
        if (M5Cardputer.Keyboard.isChange() && M5Cardputer.Keyboard.isPressed()) {
            return M5Cardputer.Keyboard.keysState().enter;
        }
        delay(10);
    }
}

void show(const String &msg, uint16_t color) {
    ui::screen("Updates");
    ui::line(0, "This build: v" + String(FW_VERSION));
    ui::line(2, msg, color);
    ui::footer("Any key to continue");
    ui::waitForKey(5000);
}

Result run(bool interactive, bool force) {
    if (strlen(FW_REPO) == 0) {
        if (interactive) show("No GitHub repo built in", TFT_RED);
        return Result::NoRepo;
    }
    if (!wifi_setup::connect(interactive)) {
        if (interactive) show("No Wi-Fi", TFT_RED);
        return Result::NoWifi;
    }
    if (interactive) {
        ui::screen("Updates");
        ui::line(0, "Checking GitHub...");
    }
    long latest = fetchLatestVersion();
    if (latest < 0) {
        if (interactive) show("Could not reach GitHub", TFT_RED);
        return Result::Failed;
    }
    if (!force && latest <= (long)FW_VERSION) {
        if (interactive) show("Up to date (latest v" + String(latest) + ")", TFT_GREEN);
        return Result::UpToDate;
    }
    if (!interactive && (uint32_t)latest == boot_guard::badVersion()) {
        return Result::SkippedBad;  // wait for a fixed release
    }
    bool go = interactive ? askYesNo(latest) : countdown(latest);
    if (!go) return Result::Postponed;
    install(latest);  // only returns on failure
    return Result::Failed;
}

}  // namespace

bool tick() {
    if (boot_guard::isPendingVerify()) return false;  // let a new build prove itself first
    if (s_nextCheckMs != 0 && (int32_t)(millis() - s_nextCheckMs) < 0) return false;
    s_nextCheckMs = millis() + cfg::kUpdateCheckIntervalMs;
    if (s_nextCheckMs == 0) s_nextCheckMs = 1;
    bool hadWifi = wifi_setup::isConnected();  // reconnecting draws a screen
    Result r     = run(false, false);
    if (r == Result::NoRepo) return false;
    return !hadWifi || r == Result::Postponed || r == Result::Failed;
}

Result checkNow(bool interactive) { return run(interactive, false); }

Result reinstallLatest() { return run(true, true); }

}  // namespace updater
