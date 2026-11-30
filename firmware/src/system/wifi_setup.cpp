#include "wifi_setup.h"

#include <M5Cardputer.h>
#include <Preferences.h>
#include <WiFi.h>

#include "ui.h"

namespace wifi_setup {

namespace {

bool s_begun = false;  // WiFi.begin() was called since the radio was last off

bool loadSaved(String &ssid, String &pass) {
    Preferences p;
    p.begin("wifi", true);
    ssid = p.getString("ssid", "");
    pass = p.getString("pass", "");
    p.end();
    return ssid.length() > 0;
}

void begin(const String &ssid, const String &pass) {
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    WiFi.begin(ssid.c_str(), pass.c_str());
    s_begun = true;
}

bool tryConnect(const String &ssid, const String &pass, uint32_t timeoutMs) {
    ui::screen("Wi-Fi");
    ui::line(0, "Connecting to");
    ui::line(1, ssid, TFT_YELLOW);
    begin(ssid, pass);
    uint32_t start = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - start < timeoutMs) {
        delay(100);
    }
    bool ok = WiFi.status() == WL_CONNECTED;
    ui::line(3, ok ? "Connected: " + WiFi.localIP().toString() : "Could not connect",
             ok ? TFT_GREEN : TFT_RED);
    delay(ok ? 600 : 1500);
    return ok;
}

void save(const String &ssid, const String &pass) {
    Preferences p;
    p.begin("wifi", false);
    p.putString("ssid", ssid);
    p.putString("pass", pass);
    p.end();
}

// Returns false if the user cancelled.
bool pickNetwork(String &ssidOut) {
    while (true) {
        ui::screen("Wi-Fi: pick a network");
        ui::line(0, "Scanning...");
        WiFi.mode(WIFI_STA);
        int n = WiFi.scanNetworks();
        if (n < 0) n = 0;
        const int shown = min(n, 5);

        ui::screen("Wi-Fi: pick a network");
        for (int i = 0; i < shown; i++) {
            String name = WiFi.SSID(i);
            if (name.length() > 22) name = name.substring(0, 22);
            ui::line(i, String(i + 1) + " " + name + " " + String(WiFi.RSSI(i)));
        }
        if (shown == 0) ui::line(0, "No networks found", TFT_RED);
        ui::footer("1-5 pick  0 type  r rescan");

        while (true) {
            if (ui::pollKey()) {
                auto ks = M5Cardputer.Keyboard.keysState();
                if (ui::isEscape(ks)) return false;
                if (ks.word.empty()) continue;
                char c = ks.word[0];
                if (c >= '1' && c < '1' + shown) {
                    ssidOut = WiFi.SSID(c - '1');
                    WiFi.scanDelete();
                    return true;
                }
                if (c == '0') {
                    WiFi.scanDelete();
                    String typed;
                    if (!ui::prompt("Wi-Fi", "Network name (SSID):", typed, false)) return false;
                    ssidOut = typed;
                    return true;
                }
                if (c == 'r') break;  // rescan
            }
            delay(10);
        }
        WiFi.scanDelete();
    }
}

bool interactiveSetup() {
    while (true) {
        String ssid;
        if (!pickNetwork(ssid)) return false;
        String pass;
        if (!ui::prompt("Wi-Fi", "Password for " + ssid + ":", pass, true)) continue;
        if (tryConnect(ssid, pass, 15000)) {
            save(ssid, pass);
            return true;
        }
    }
}

}  // namespace

bool isConnected() { return WiFi.status() == WL_CONNECTED; }

bool hasSaved() {
    Preferences p;
    p.begin("wifi", true);
    bool saved = p.getString("ssid", "").length() > 0;
    p.end();
    return saved;
}

bool isOn() { return WiFi.getMode() != WIFI_OFF; }

bool start() {
    if (isOn() && s_begun) return true;  // already connected or connecting
    String ssid, pass;
    if (!loadSaved(ssid, pass)) return false;
    begin(ssid, pass);
    return true;
}

bool on(uint32_t timeoutMs, bool (*cancel)()) {
    if (isConnected()) return true;
    if (!start()) return false;
    uint32_t t0 = millis();
    while (!isConnected() && millis() - t0 < timeoutMs) {
        if (cancel && cancel()) break;
        delay(20);
    }
    return isConnected();
}

void off() {
    s_begun = false;
    if (!isOn()) return;
    WiFi.disconnect(true);
    WiFi.mode(WIFI_OFF);  // esp_wifi_stop + esp_wifi_deinit: frees the driver
}

bool connect(bool interactive) {
    if (isConnected()) return true;
    String ssid, pass;
    loadSaved(ssid, pass);

    if (ssid.length() && tryConnect(ssid, pass, 12000)) return true;
    if (!interactive) return false;
    return interactiveSetup();
}

bool reconfigure() {
    WiFi.disconnect(true);
    s_begun = false;
    if (interactiveSetup()) return true;
    start();  // cancelled: back to the saved network, if any
    return false;
}

}  // namespace wifi_setup
