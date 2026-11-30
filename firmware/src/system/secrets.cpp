#include "secrets.h"

#include <M5Cardputer.h>
#include <Preferences.h>
#include <SD.h>
#include <esp_random.h>
#include <mbedtls/gcm.h>
#include <mbedtls/md.h>
#include <mbedtls/pkcs5.h>
#include <string.h>

#include <vector>

#include "../app/sakura_files.h"
#include "secret_format.h"
#include "storage.h"
#include "ui.h"
#include "wifi_setup.h"

namespace secrets {

namespace {

namespace fmt = secret_format;

constexpr const char *kFile  = "/files_sakura/configs/passphrase.json";
constexpr const char *kPrefs = "secrets";  // NVS: "key" (32 bytes), "salt" (its salt)
// PBKDF2 rounds for a new passphrase. More makes guessing from a copy of the
// card slower, and setting or unlocking slower too (a few seconds here).
// Stored in passphrase.json, so it can change without breaking old files.
constexpr uint32_t kIterations = 60000;

// Everything that keeps secrets on the card. When the key changes, each one
// first holds its secrets in plain text in memory, then saves them again
// with the new key (or in plain text when the passphrase is removed). After
// an unlock or a fresh start each one reads its secrets again.
struct Owner {
    void (*hold)();
    void (*store)();
    void (*reload)();
};
const Owner kOwners[] = {
    {wifi_setup::holdSecrets, wifi_setup::storeSecrets, wifi_setup::reloadSecrets},
};

bool s_loaded     = false;
bool s_loadedNoSd = false;
State s_state     = State::None;
uint8_t s_key[fmt::kKeyLen];
fmt::PassFile s_file;
bool s_haveFile = false;  // passphrase.json read and valid
bool s_fileBad  = false;  // passphrase.json there but unreadable

// ----------------------------------------------------------------- crypto ---

bool derive(const std::string &pass, const std::string &salt, uint32_t iterations,
            uint8_t key[fmt::kKeyLen]) {
    return mbedtls_pkcs5_pbkdf2_hmac_ext(MBEDTLS_MD_SHA256, (const unsigned char *)pass.data(),
                                         pass.size(), (const unsigned char *)salt.data(),
                                         salt.size(), iterations, fmt::kKeyLen, key) == 0;
}

bool seal(const uint8_t key[fmt::kKeyLen], const std::string &plain, std::string &out) {
    uint8_t nonce[fmt::kNonceLen], tag[fmt::kTagLen];
    esp_fill_random(nonce, sizeof(nonce));
    std::string cipher(plain.size(), '\0');
    mbedtls_gcm_context g;
    mbedtls_gcm_init(&g);
    int rc = mbedtls_gcm_setkey(&g, MBEDTLS_CIPHER_ID_AES, key, fmt::kKeyLen * 8);
    if (rc == 0)
        rc = mbedtls_gcm_crypt_and_tag(&g, MBEDTLS_GCM_ENCRYPT, plain.size(), nonce, sizeof(nonce),
                                       nullptr, 0, (const uint8_t *)plain.data(),
                                       (uint8_t *)&cipher[0], sizeof(tag), tag);
    mbedtls_gcm_free(&g);
    if (rc != 0) return false;
    out = fmt::pack(std::string((const char *)nonce, sizeof(nonce)),
                    cipher + std::string((const char *)tag, sizeof(tag)));
    return true;
}

bool open(const uint8_t key[fmt::kKeyLen], const std::string &env, std::string &out) {
    std::string nonce, cipher, tag;
    if (!fmt::unpack(env, nonce, cipher, tag)) return false;
    std::string plain(cipher.size(), '\0');
    mbedtls_gcm_context g;
    mbedtls_gcm_init(&g);
    int rc = mbedtls_gcm_setkey(&g, MBEDTLS_CIPHER_ID_AES, key, fmt::kKeyLen * 8);
    if (rc == 0)
        rc = mbedtls_gcm_auth_decrypt(&g, cipher.size(), (const uint8_t *)nonce.data(), nonce.size(),
                                      nullptr, 0, (const uint8_t *)tag.data(), tag.size(),
                                      (const uint8_t *)cipher.data(), (uint8_t *)&plain[0]);
    mbedtls_gcm_free(&g);
    if (rc != 0) return false;
    out = plain;
    return true;
}

// ------------------------------------------------------------- the state ---

bool readKey(uint8_t key[fmt::kKeyLen], std::string &salt) {
    Preferences p;
    p.begin(kPrefs, true);
    bool ok = p.getBytes("key", key, fmt::kKeyLen) == fmt::kKeyLen;
    char buf[64];
    size_t n = p.getBytes("salt", buf, sizeof(buf));
    p.end();
    salt.assign(buf, n);
    return ok;
}

void writeKey(const uint8_t key[fmt::kKeyLen], const std::string &salt) {
    Preferences p;
    p.begin(kPrefs, false);
    p.putBytes("key", key, fmt::kKeyLen);
    p.putBytes("salt", salt.data(), salt.size());
    p.end();
}

void clearKey() {
    Preferences p;
    p.begin(kPrefs, false);
    p.clear();
    p.end();
    memset(s_key, 0, sizeof(s_key));
}

void load() {
    s_loaded   = true;
    s_haveFile = false;
    s_fileBad  = false;
    std::string salt;
    bool haveKey = readKey(s_key, salt);
    bool card    = storage::mount();
    s_loadedNoSd = !card;
    std::string text;
    if (card && storage::readText(kFile, text)) {
        s_haveFile = fmt::parse(text, s_file);
        s_fileBad  = !s_haveFile;
    }
    if (s_haveFile) s_state = haveKey && salt == s_file.salt ? State::Unlocked : State::Locked;
    else if (s_fileBad) s_state = State::Locked;  // can only start over
    else if (!card) s_state = haveKey ? State::Unlocked : State::None;  // card out: use the key
    else s_state = State::None;
}

void ensureLoaded() {
    if (!s_loaded || (s_loadedNoSd && storage::mounted())) load();
}

// A new passphrase: new salt and key, file on the card, key in flash.
bool applyNew(const std::string &pass) {
    fmt::PassFile f;
    uint8_t salt[fmt::kSaltLen], key[fmt::kKeyLen];
    esp_fill_random(salt, sizeof(salt));
    f.salt       = std::string((const char *)salt, sizeof(salt));
    f.iterations = kIterations;
    if (!derive(pass, f.salt, f.iterations, key) || !seal(key, fmt::kCheckText, f.check)) return false;
    if (!storage::writeText(kFile, fmt::serialize(f))) return false;  // flash only after the card
    writeKey(key, f.salt);
    memcpy(s_key, key, sizeof(key));
    s_file     = f;
    s_haveFile = true;
    s_fileBad  = false;
    s_state    = State::Unlocked;
    return true;
}

// ---------------------------------------------------------------- screens ---

void message(const String &a, const String &b, uint16_t color) {
    ui::screen("Device passphrase");
    ui::line(0, a, color);
    if (b.length()) ui::line(1, b, color);
    ui::footer("Any key to continue");
    ui::waitForKey(4000);
}

bool confirm(const String &a, const String &b, const String &c) {
    ui::screen("Device passphrase");
    ui::line(0, a, TFT_YELLOW);
    ui::line(1, b);
    ui::line(2, c);
    ui::footer("Enter=yes  other key=no");
    while (!ui::pollKey()) delay(10);
    return M5Cardputer.Keyboard.keysState().enter;
}

void working() {
    ui::screen("Device passphrase");
    ui::line(0, "Working... (a few seconds)");
}

// Asks for a new passphrase twice. False if cancelled or not accepted.
bool askNew(std::string &out) {
    String a, b;
    if (!ui::promptSecret("Device passphrase", "New passphrase (8+ characters):", a)) return false;
    if (a.length() < kMinLength) {
        message("Too short: use at least 8", "characters. Longer is safer.", TFT_RED);
        return false;
    }
    if (!ui::promptSecret("Device passphrase", "Type it again:", b)) return false;
    if (a != b) {
        message("The two did not match.", "Nothing was changed.", TFT_RED);
        return false;
    }
    out = a.c_str();
    return true;
}

void setOrChange() {
    std::string pass;
    if (!askNew(pass)) return;
    if (!storage::mount()) {
        message("No SD card.", "The passphrase lives on the card.", TFT_RED);
        return;
    }
    working();
    for (auto &o : kOwners) o.hold();
    bool ok = applyNew(pass);
    if (ok)
        for (auto &o : kOwners) o.store();
    message(ok ? "Passphrase set. Secrets on" : "Could not save it to the card.",
            ok ? "the card are now encrypted." : "Nothing was changed.", ok ? TFT_GREEN : TFT_RED);
}

void removePassphrase() {
    if (!confirm("Remove the passphrase?", "Secrets on the card will be", "saved in plain text again."))
        return;
    for (auto &o : kOwners) o.hold();
    SD.remove(kFile);
    clearKey();
    s_haveFile = false;
    s_state    = State::None;
    for (auto &o : kOwners) o.store();
    message("Passphrase removed.", "", TFT_GREEN);
}

void startOver() {
    if (!confirm("Forgot it? Start over.", "Secrets saved with it can't be", "read; type them again."))
        return;
    // Keep the old file aside (it only holds a salt and a check value).
    if (storage::mount() && SD.exists(kFile))
        SD.rename(kFile, sakura_files::freshName("/files_sakura/configs/passphrase_old", ".json"));
    clearKey();
    s_haveFile = false;
    s_fileBad  = false;
    s_state    = State::None;
    for (auto &o : kOwners) o.reload();
    message("Started over: no passphrase.", "Set a new one in this screen.", TFT_GREEN);
}

}  // namespace

State state() {
    ensureLoaded();
    return s_state;
}

bool isEncrypted(const std::string &s) { return fmt::isEnvelope(s); }

bool encrypt(const std::string &plain, std::string &out) {
    return state() == State::Unlocked && seal(s_key, plain, out);
}

bool decrypt(const std::string &env, std::string &out) {
    return state() == State::Unlocked && open(s_key, env, out);
}

bool unlockPrompt() {
    if (state() == State::Unlocked) return true;
    if (s_state == State::None) return false;
    if (!s_haveFile) {
        message("passphrase.json can't be read.", "Use \"Forgot it: start over\".", TFT_RED);
        return false;
    }
    String typed;
    if (!ui::promptSecret("Device passphrase", "Type the device passphrase:", typed)) return false;
    working();
    uint8_t key[fmt::kKeyLen];
    std::string check;
    bool ok = derive(typed.c_str(), s_file.salt, s_file.iterations, key) &&
              open(key, s_file.check, check) && check == fmt::kCheckText;
    if (!ok) {
        message("Wrong passphrase.", "", TFT_RED);
        return false;
    }
    writeKey(key, s_file.salt);
    memcpy(s_key, key, sizeof(key));
    s_state = State::Unlocked;
    for (auto &o : kOwners) o.reload();
    message("Unlocked.", "", TFT_GREEN);
    return true;
}

void settings() {
    load();  // the card may have changed
    int sel = 0;
    while (true) {
        std::vector<String> items;
        String status;
        uint16_t color = TFT_LIGHTGREY;
        switch (s_state) {
            case State::None:
                status = "Off: card secrets in plain text";
                items  = {"Set a passphrase"};
                break;
            case State::Locked:
                status = "Locked: type it to read secrets";
                color  = TFT_YELLOW;
                items  = {"Unlock: type passphrase", "Forgot it: start over"};
                break;
            case State::Unlocked:
                status = "On: card secrets encrypted";
                color  = TFT_GREEN;
                items  = {"Change passphrase", "Remove passphrase"};
                break;
        }
        int n = items.size();
        sel   = constrain(sel, 0, n - 1);
        ui::screen("Device passphrase");
        ui::line(0, status, color);
        for (int i = 0; i < n; i++)
            ui::line(2 + i, (i == sel ? "> " : "  ") + items[i], i == sel ? TFT_CYAN : TFT_WHITE);
        ui::footer("Enter choose   Fn+` back");

        while (!ui::pollKey()) delay(10);
        auto &kb = M5Cardputer.Keyboard;
        auto ks  = kb.keysState();
        if (ui::isEscape(ks) || kb.isKeyPressed('`') || ks.del) return;
        if (ks.up || kb.isKeyPressed(';')) sel = (sel + n - 1) % n;
        else if (ks.down || kb.isKeyPressed('.')) sel = (sel + 1) % n;
        else if (ks.enter) {
            if (s_state == State::None) setOrChange();
            else if (s_state == State::Locked) sel == 0 ? (void)unlockPrompt() : startOver();
            else if (sel == 0) setOrChange();
            else removePassphrase();
        }
    }
}

}  // namespace secrets
