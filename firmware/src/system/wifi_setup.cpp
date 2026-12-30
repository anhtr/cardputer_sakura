#include "wifi_setup.h"

#include <M5Cardputer.h>
#include <Preferences.h>
#include <SD.h>
#include <WiFi.h>

#include "../app/sakura_files.h"
#include "secrets.h"
#include "storage.h"
#include "ui.h"
#include "wifi_list.h"

namespace wifi_setup {

namespace {

// The saved networks live on the SD card (survive a reflash, many networks;
// ADR 0018). Flash ("wifi" in NVS) keeps the last network added or joined
// from the settings screen, so a boot without the card can still connect;
// it is merged into the card's list when there is one.
constexpr const char *kFile = "/files_sakura/configs/wifi.json";

constexpr uint32_t kScanMs = 10000;  // an async scan that takes longer has failed
constexpr uint32_t kJoinMs = 20000;  // not connected this long: scan again (2+ networks)

std::vector<wifi_list::Network> s_list;
bool s_loaded      = false;
bool s_loadedNoSd  = false;  // loaded without a card: load again once there is one
bool s_fileBad     = false;  // wifi.json read but not valid JSON: set aside before saving
bool s_readError   = false;  // wifi.json there but could not be read: never overwrite it

enum class Phase { Idle, Scanning, Joining };
bool s_begun      = false;  // start() or a join since the radio was last off
Phase s_phase     = Phase::Idle;
uint32_t s_phaseMs = 0;
uint32_t s_lastOkMs = 0;
std::string s_joinSsid;  // the network the last join asked for

// ------------------------------------------------------------ the list ---

// Index of the first network whose password is known, or -1.
int firstUsable() {
    for (size_t k = 0; k < s_list.size(); k++)
        if (!s_list[k].locked) return (int)k;
    return -1;
}

int usableCount() {
    int n = 0;
    for (auto &x : s_list) n += !x.locked;
    return n;
}

// Fills in passEnc from pass before saving: encrypted with the device
// passphrase when it is set (ADR 0019), else plain. Locked entries
// (password unknown) keep the encrypted text they had. False if a password
// must be encrypted and that failed: then nothing may be written, rather
// than a plain-text password.
bool sealPasswords() {
    bool encrypt = secrets::encryptOnSave();
    for (auto &n : s_list) {
        if (n.locked) continue;
        if (!encrypt) {
            n.passEnc.clear();
            continue;
        }
        std::string env;
        if (!secrets::encrypt(n.pass, env)) return false;
        n.passEnc = env;
    }
    return true;
}

// Writes the list to the card (storage::writeText swaps in a temporary
// file, so a power cut never leaves half a file). False if nothing was
// written: no card, the existing file could not be read or set aside, or
// encryption failed.
bool persist() {
    if (!storage::mount() || s_readError) return false;
    if (s_fileBad && SD.exists(kFile)) {
        // Keep a file we could not parse (hand-edited?) instead of overwriting it.
        if (!SD.rename(kFile, sakura_files::freshName("/files_sakura/configs/wifi_unreadable", ".json")))
            return false;
        s_fileBad = false;
    }
    if (!sealPasswords()) return false;
    return storage::writeText(kFile, wifi_list::serialize(s_list));
}

void readFlash(wifi_list::Network &n) {
    Preferences p;
    p.begin("wifi", true);
    n.ssid = p.getString("ssid", "").c_str();
    n.pass = p.getString("pass", "").c_str();
    p.end();
}

void writeFlash(const wifi_list::Network &n) {
    wifi_list::Network old;
    readFlash(old);
    if (old.ssid == n.ssid && old.pass == n.pass) return;  // spare the flash
    Preferences p;
    p.begin("wifi", false);
    p.putString("ssid", n.ssid.c_str());
    p.putString("pass", n.pass.c_str());
    p.end();
}

void load() {
    s_list.clear();
    s_fileBad    = false;
    s_readError  = false;
    bool sd      = storage::mount();
    s_loadedNoSd = !sd;
    bool resave  = false;
    if (sd) {
        std::string text;
        storage::ReadResult r = storage::readText(kFile, text);
        if (r == storage::ReadResult::Error) {
            s_readError = true;  // leave the file alone; load() tries again later
            Serial.println("[wifi] wifi.json could not be read; not touching it");
        } else if (r == storage::ReadResult::Ok && !wifi_list::parse(text, s_list)) {
            s_list.clear();
            s_fileBad = true;
            Serial.println("[wifi] wifi.json is not valid; it is kept aside on the next save");
        }
    }
    bool unlocked = secrets::state() == secrets::State::Unlocked;
    for (auto &n : s_list) {
        if (!n.pass.empty() || n.passEnc.empty()) {
            // Plain password (maybe typed on a computer): encrypt it on the
            // next save if there is a passphrase.
            n.passEnc.clear();
            resave = resave || unlocked;
        } else if (!secrets::decrypt(n.passEnc, n.pass)) {
            n.locked = true;  // no key yet, or another passphrase: keep it as it is
        }
    }
    wifi_list::Network last;
    readFlash(last);
    if (!last.ssid.empty() && wifi_list::find(s_list, last.ssid) < 0) {
        s_list.push_back(last);
        resave = true;  // first boot with the file: move it onto the card
    }
    s_loaded = true;
    if (sd && !s_fileBad && resave) persist();
}

void ensureLoaded() {
    if (!s_loaded || s_readError || (s_loadedNoSd && storage::mounted())) load();
}

// --------------------------------------------------------- connecting ---

void radioOn() {
    if (WiFi.getMode() != WIFI_STA) WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
}

void join(const wifi_list::Network &n) {
    radioOn();
    WiFi.begin(n.ssid.c_str(), n.pass.c_str());
    s_joinSsid = n.ssid;
    s_begun   = true;
    s_phase   = Phase::Joining;
    s_phaseMs = millis();
}

void scan() {
    radioOn();
    WiFi.disconnect();  // a scan fails while a join is in progress
    WiFi.scanDelete();
    WiFi.scanNetworks(true);
    s_begun   = true;
    s_phase   = Phase::Scanning;
    s_phaseMs = millis();
}

// Picks the saved network with the strongest signal from a finished scan,
// or the first usable saved one if none was seen (auto-reconnect keeps trying it,
// and tick() scans again after kJoinMs).
void joinBest(int found) {
    std::vector<std::string> seen;
    std::vector<int> rssi;
    for (int k = 0; k < found; k++) {
        seen.push_back(WiFi.SSID(k).c_str());
        rssi.push_back(WiFi.RSSI(k));
    }
    WiFi.scanDelete();
    int pick = wifi_list::best(s_list, seen, rssi);
    if (pick < 0) pick = firstUsable();
    if (pick >= 0) join(s_list[pick]);
}

bool escPressed() { return ui::pollKey() && ui::isEscape(M5Cardputer.Keyboard.keysState()); }

// Joins one network, showing it on screen. Fn+` gives up.
bool tryConnect(const wifi_list::Network &n, uint32_t timeoutMs) {
    ui::screen("Wi-Fi");
    ui::line(0, "Connecting to");
    ui::line(1, n.ssid.c_str(), TFT_YELLOW);
    ui::footer("Fn+Esc cancel");
    join(n);
    uint32_t t0 = millis();
    while (!isConnected() && millis() - t0 < timeoutMs) {
        if (escPressed()) break;
        delay(20);
    }
    bool ok = isConnected();
    ui::line(3, ok ? "Connected: " + WiFi.localIP().toString() : String("Could not connect"),
             ok ? TFT_GREEN : TFT_RED);
    delay(ok ? 600 : 1500);
    return ok;
}

// ------------------------------------------------------ settings screen ---

// Returns false if the user cancelled.
bool pickNetwork(String &ssidOut) {
    while (true) {
        ui::screen("Wi-Fi: pick a network");
        ui::line(0, "Scanning...");
        radioOn();
        WiFi.disconnect();
        s_phase = Phase::Idle;
        int n   = WiFi.scanNetworks();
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
                if (ui::isEscape(ks)) {
                    WiFi.scanDelete();
                    return false;
                }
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
                    return ssidOut.length() > 0;
                }
                if (c == 'r') break;  // rescan
            }
            delay(10);
        }
        WiFi.scanDelete();
    }
}

// Saves a network the user added. Says so if there is no card to keep it on.
void saveNetwork(const wifi_list::Network &n, bool joined) {
    wifi_list::upsert(s_list, n);
    bool card  = storage::mount();
    bool saved = card && persist();
    if (joined || !card) writeFlash(n);
    if (card && !saved) {
        ui::screen("Wi-Fi");
        ui::line(0, "Could not save to the SD card.", TFT_RED);
        ui::line(1, "It is kept until power off.", TFT_RED);
        ui::waitForKey(4000);
    } else if (!card) {
        ui::screen("Wi-Fi");
        ui::line(0, "No SD card: saved in flash only.", TFT_YELLOW);
        ui::line(1, "Flash keeps one network.", TFT_YELLOW);
        ui::waitForKey(3000);
    } else if (secrets::state() == secrets::State::Locked) {
        ui::screen("Wi-Fi");
        ui::line(0, "Device passphrase is locked:", TFT_YELLOW);
        ui::line(1, "saved in plain text until you", TFT_YELLOW);
        ui::line(2, "unlock it in Settings.", TFT_YELLOW);
        ui::waitForKey(4000);
    }
}

void addNetwork() {
    String ssid;
    if (!pickNetwork(ssid)) return;
    String pass;
    if (!ui::promptSecret("Wi-Fi", "Password for " + ssid + ":", pass)) return;
    wifi_list::Network n{ssid.c_str(), pass.c_str()};
    if (tryConnect(n, 15000)) {
        saveNetwork(n, true);
        return;
    }
    ui::screen("Wi-Fi");
    ui::line(0, "Could not connect to");
    ui::line(1, ssid, TFT_YELLOW);
    ui::line(3, "Save it anyway?");
    ui::footer("Enter=save  other key=no");
    while (!ui::pollKey()) delay(10);
    if (M5Cardputer.Keyboard.keysState().enter) saveNetwork(n, false);
}

void forgetNetwork(int k) {
    std::string ssid = s_list[k].ssid;
    ui::screen("Wi-Fi");
    ui::line(0, "Forget this network?");
    ui::line(1, ssid.c_str(), TFT_YELLOW);
    ui::footer("Enter=forget  other key=no");
    while (!ui::pollKey()) delay(10);
    if (!M5Cardputer.Keyboard.keysState().enter) return;
    wifi_list::remove(s_list, ssid);
    if (storage::mount() && !persist()) {
        ui::screen("Wi-Fi");
        ui::line(0, "Could not save to the SD card:", TFT_RED);
        ui::line(1, "it comes back after power off.", TFT_RED);
        ui::waitForKey(4000);
    }
    wifi_list::Network last;
    readFlash(last);
    if (last.ssid == ssid) {  // or load() would bring it back
        Preferences p;
        p.begin("wifi", false);
        p.clear();
        p.end();
    }
    // Connected to it, or still trying to join it: stop.
    bool joining = s_begun && s_phase == Phase::Joining && s_joinSsid == ssid;
    if (joining || (isConnected() && WiFi.SSID() == ssid.c_str())) off();
}

void drawSettings(int sel, int scroll) {
    ui::screen("Wi-Fi networks");
    const int rows = 5;
    String current = isConnected() ? WiFi.SSID() : String();
    for (int r = 0; r < rows; r++) {
        int i = scroll + r;
        if (i > (int)s_list.size()) break;
        String text;
        uint16_t color = TFT_WHITE;
        if (i == 0) {
            text  = "+ Add a network";
            color = TFT_LIGHTGREY;
        } else {
            text = s_list[i - 1].ssid.c_str();
            if (text.length() > 22) text = text.substring(0, 22);
            if (s_list[i - 1].locked) {
                text += "  (locked)";
                color = TFT_DARKGREY;
            } else if (current.length() && current == s_list[i - 1].ssid.c_str()) {
                text += "  (on)";
                color = TFT_GREEN;
            }
        }
        ui::line(r, (i == sel ? "> " : "  ") + text, i == sel ? TFT_CYAN : color);
    }
    ui::footer(sel == 0 ? "Enter add   Fn+Esc back" : "Enter join  Del forget  Fn+Esc back");
}

}  // namespace

bool isConnected() { return WiFi.status() == WL_CONNECTED; }

bool hasSaved() {
    ensureLoaded();
    return firstUsable() >= 0;
}

bool holdSecrets() {
    ensureLoaded();
    return !s_readError;  // a file we could not read cannot be re-encrypted
}
bool storeSecrets() { return persist(); }
void reloadSecrets() { load(); }

bool isOn() { return WiFi.getMode() != WIFI_OFF; }

bool start() {
    ensureLoaded();
    int first = firstUsable();
    if (first < 0) return false;
    if (isOn() && s_begun) return true;  // already connected or connecting
    if (usableCount() == 1) join(s_list[first]);
    else scan();
    return true;
}

void tick() {
    if (!s_begun || !isOn()) return;
    uint32_t now = millis();
    if (isConnected()) {
        s_lastOkMs = now;
        return;
    }
    if (s_phase == Phase::Scanning) {
        int n = WiFi.scanComplete();
        if (n == WIFI_SCAN_RUNNING && now - s_phaseMs < kScanMs) return;
        joinBest(n > 0 ? n : 0);
        return;
    }
    // Not connected for a while (out of range, or moved): with more than one
    // saved network, look again for the strongest.
    if (s_phase == Phase::Joining && usableCount() > 1) {
        uint32_t since = (int32_t)(s_lastOkMs - s_phaseMs) > 0 ? s_lastOkMs : s_phaseMs;
        if (now - since > kJoinMs) scan();
    }
}

bool on(uint32_t timeoutMs, bool (*cancel)()) {
    if (isConnected()) return true;
    if (!start()) return false;
    uint32_t t0 = millis();
    while (!isConnected() && millis() - t0 < timeoutMs) {
        if (cancel && cancel()) break;
        tick();
        delay(20);
    }
    return isConnected();
}

void off() {
    s_begun = false;
    s_phase = Phase::Idle;
    if (!isOn()) return;
    WiFi.scanDelete();
    WiFi.disconnect(true);
    WiFi.mode(WIFI_OFF);  // esp_wifi_stop + esp_wifi_deinit: frees the driver
}

bool startAlone() {
    off();  // also s_begun = false: tick() leaves the radio alone, start() joins again
    return WiFi.mode(WIFI_STA);
}

bool connect(bool interactive) {
    if (isConnected()) return true;
    if (hasSaved()) {
        ui::screen("Wi-Fi");
        ui::line(0, "Connecting to Wi-Fi...");
        ui::footer("Fn+Esc cancel");
        if (on(15000, escPressed)) return true;
        ui::line(1, "Could not connect", TFT_RED);
        delay(1200);
    }
    if (!interactive) return false;
    return settings();
}

bool settings() {
    load();  // the card may have changed, or the file been edited
    int sel = 0, scroll = 0;
    const int rows = 5;
    drawSettings(sel, scroll);
    while (true) {
        if (ui::pollKey()) {
            auto &kb = M5Cardputer.Keyboard;
            auto ks  = kb.keysState();
            int n    = (int)s_list.size() + 1;
            if (ui::isEscape(ks) || kb.isKeyPressed('`')) break;
            if (ks.up || kb.isKeyPressed(';')) {
                sel = (sel + n - 1) % n;
            } else if (ks.down || kb.isKeyPressed('.')) {
                sel = (sel + 1) % n;
            } else if (ks.enter) {
                if (sel == 0) addNetwork();
                else if (s_list[sel - 1].locked) secrets::unlockPrompt();  // reloads the list
                else if (tryConnect(s_list[sel - 1], 15000)) writeFlash(s_list[sel - 1]);
            } else if ((ks.del || ks.backspace) && sel > 0) {
                forgetNetwork(sel - 1);
            } else {
                continue;
            }
            n   = (int)s_list.size() + 1;
            sel = constrain(sel, 0, n - 1);
            if (sel < scroll) scroll = sel;
            if (sel >= scroll + rows) scroll = sel - rows + 1;
            drawSettings(sel, scroll);
        }
        delay(10);
    }
    // Back to normal: keep a working connection, else connect in the background.
    if (!isConnected()) {
        off();
        start();
    }
    return isConnected();
}

}  // namespace wifi_setup
