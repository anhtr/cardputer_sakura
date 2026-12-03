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

#include "../app/file_sync.h"
#include "../app/sakura_files.h"
#include "secret_format.h"
#include "storage.h"
#include "ui.h"
#include "wifi_setup.h"

namespace secrets {

namespace {

namespace fmt = secret_format;

constexpr const char *kFile = "/files_sakura/configs/passphrase.json";
// While a passphrase change is in progress (see "Changing the key" below).
constexpr const char *kNext  = "/files_sakura/configs/passphrase.next.json";
// NVS: "key"/"salt" (the current key and its salt), "nkey"/"nsalt" (the new
// key while a change is in progress).
constexpr const char *kPrefs = "secrets";
// PBKDF2 rounds for a new passphrase. More makes guessing from a copy of the
// card slower, and setting or unlocking slower too (a few seconds here).
// Stored in passphrase.json, so it can change without breaking old files.
constexpr uint32_t kIterations = 60000;

// Everything that keeps secrets on the card. When the key changes, each one
// first holds its secrets in plain text in memory (hold), then saves them
// again with the new key, or in plain text when the passphrase is removed
// (store). Both return false on failure, and the change then keeps the old
// key. After an unlock or a fresh start each one reads its secrets again.
struct Owner {
    bool (*hold)();
    bool (*store)();
    void (*reload)();
};
const Owner kOwners[] = {
    {wifi_setup::holdSecrets, wifi_setup::storeSecrets, wifi_setup::reloadSecrets},
    {file_sync::holdSecrets, file_sync::storeSecrets, file_sync::reloadSecrets},  // ADR 0025
};

bool s_loaded     = false;
bool s_loadedNoSd = false;
State s_state     = State::None;
uint8_t s_key[fmt::kKeyLen];     // encrypts (and decrypts)
uint8_t s_oldKey[fmt::kKeyLen];  // also decrypts, while a change is in progress
bool s_haveOld = false;
fmt::PassFile s_file;            // passphrase.json
fmt::PassFile s_next;            // passphrase.next.json, while a change is in progress
bool s_pending   = false;        // a change is in progress (s_key is the new key)
bool s_plainSave = false;        // removing: owners save in plain text
bool s_haveFile  = false;        // passphrase.json read and valid
bool s_fileBad   = false;        // passphrase.json there but unreadable or invalid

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

bool readKeyPair(const char *keyName, const char *saltName, uint8_t key[fmt::kKeyLen],
                 std::string &salt) {
    Preferences p;
    p.begin(kPrefs, true);
    bool ok = p.getBytes(keyName, key, fmt::kKeyLen) == fmt::kKeyLen;
    char buf[64];
    size_t n = p.getBytes(saltName, buf, sizeof(buf));
    p.end();
    salt.assign(buf, n);
    return ok && n > 0;
}

bool writeKeyPair(const char *keyName, const char *saltName, const uint8_t key[fmt::kKeyLen],
                  const std::string &salt) {
    Preferences p;
    p.begin(kPrefs, false);
    bool ok = p.putBytes(keyName, key, fmt::kKeyLen) == fmt::kKeyLen &&
              p.putBytes(saltName, salt.data(), salt.size()) == salt.size();
    p.end();
    return ok;
}

void removeKeys(const char *keyName, const char *saltName) {
    Preferences p;
    p.begin(kPrefs, false);
    p.remove(keyName);
    p.remove(saltName);
    p.end();
}

void clearAllKeys() {
    Preferences p;
    p.begin(kPrefs, false);
    p.clear();
    p.end();
    memset(s_key, 0, sizeof(s_key));
    memset(s_oldKey, 0, sizeof(s_oldKey));
    s_haveOld = false;
    s_pending = false;
}

// Reads a passphrase file. Missing: false, bad = false. There but unreadable
// or invalid: false, bad = true.
bool readPassFile(const char *path, fmt::PassFile &f, bool &bad) {
    std::string text;
    storage::ReadResult r = storage::readText(path, text);
    bad = r == storage::ReadResult::Error || (r == storage::ReadResult::Ok && !fmt::parse(text, f));
    return r == storage::ReadResult::Ok && !bad;
}

void load() {
    s_loaded   = true;
    s_haveOld  = false;
    s_pending  = false;
    std::string salt, nsalt;
    uint8_t nkey[fmt::kKeyLen];
    bool haveKey  = readKeyPair("key", "salt", s_key, salt);
    bool havePend = readKeyPair("nkey", "nsalt", nkey, nsalt);
    bool card     = storage::mount();
    s_loadedNoSd  = !card;
    s_haveFile    = card && readPassFile(kFile, s_file, s_fileBad);
    if (!card) s_fileBad = false;

    // A change in progress needs both halves: the new key in flash and the
    // new file on the card, with the same salt.
    bool nextBad = false;
    if (card && readPassFile(kNext, s_next, nextBad) && havePend && s_next.salt == nsalt) {
        if (haveKey && s_haveFile && salt == s_file.salt) {
            memcpy(s_oldKey, s_key, sizeof(s_key));
            s_haveOld = true;
        }
        memcpy(s_key, nkey, sizeof(nkey));
        s_pending = true;
        s_state   = State::Unlocked;
        return;
    }
    // The new file without the new key: nothing was encrypted with it yet.
    if (card && !havePend && SD.exists(kNext)) storage::removeText(kNext);

    if (s_haveFile) s_state = haveKey && salt == s_file.salt ? State::Unlocked : State::Locked;
    else if (s_fileBad) s_state = State::Locked;  // there but unreadable: can only start over
    else if (!card) s_state = haveKey ? State::Unlocked : State::None;  // card out: use the key
    else s_state = State::None;
}

void ensureLoaded() {
    if (!s_loaded || (s_loadedNoSd && storage::mounted())) load();
}

bool holdAll() {
    for (auto &o : kOwners)
        if (!o.hold()) return false;
    return true;
}

bool storeAll() {
    bool ok = true;
    for (auto &o : kOwners) ok = o.store() && ok;  // try every owner
    return ok;
}

// ---- Changing the key --------------------------------------------------
// A change must survive a power cut at any point without losing secrets:
//   1. Every owner holds its secrets in memory (decrypted with the old key).
//   2. The new key's file goes to the card (passphrase.next.json), then the
//      new key to flash ("nkey"). From here on, decrypt() accepts the old or
//      the new key, also after a reboot (load() sees both halves).
//   3. Every owner saves with the new key.
//   4. Only then the change is committed: passphrase.json and "key" become
//      the new ones, and the "next" copies are removed.
// A cut before step 2 ends leaves the old setup as it was. A cut after it is
// finished at the next boot by resume(). The old key is only dropped once
// nothing on the card needs it.

bool commit() {
    if (!storage::writeText(kFile, fmt::serialize(s_next))) return false;
    if (!writeKeyPair("key", "salt", s_key, s_next.salt)) return false;
    removeKeys("nkey", "nsalt");
    storage::removeText(kNext);
    s_file     = s_next;
    s_haveFile = true;
    s_fileBad  = false;
    s_pending  = false;
    s_haveOld  = false;
    memset(s_oldKey, 0, sizeof(s_oldKey));
    return true;
}

// Steps 2 to 4 for a new passphrase. False if it stopped before step 2
// finished (nothing changed) or later (finished at the next boot).
enum class Change { Done, NotStarted, Unfinished };
Change change(const std::string &pass) {
    fmt::PassFile f;
    uint8_t salt[fmt::kSaltLen], key[fmt::kKeyLen];
    esp_fill_random(salt, sizeof(salt));
    f.salt       = std::string((const char *)salt, sizeof(salt));
    f.iterations = kIterations;
    if (!derive(pass, f.salt, f.iterations, key) || !seal(key, fmt::kCheckText, f.check))
        return Change::NotStarted;
    if (!storage::writeText(kNext, fmt::serialize(f))) return Change::NotStarted;
    if (!writeKeyPair("nkey", "nsalt", key, f.salt)) {
        storage::removeText(kNext);
        return Change::NotStarted;
    }
    if (s_state == State::Unlocked) {
        memcpy(s_oldKey, s_key, sizeof(s_key));
        s_haveOld = true;
    }
    memcpy(s_key, key, sizeof(key));
    s_next    = f;
    s_pending = true;
    s_state   = State::Unlocked;
    if (!storeAll() || !commit()) return Change::Unfinished;
    return Change::Done;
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

// Finishes a change left half done (power cut, or a save that failed).
// True if none is left.
bool finishPending() {
    if (!s_pending) return true;
    return holdAll() && storeAll() && commit();
}

void setOrChange() {
    if (!finishPending()) {
        message("An earlier change is unfinished:", "check the SD card, then retry.", TFT_RED);
        return;
    }
    std::string pass;
    if (!askNew(pass)) return;
    if (!storage::mount()) {
        message("No SD card.", "The passphrase lives on the card.", TFT_RED);
        return;
    }
    working();
    if (!holdAll()) {
        message("Could not read the saved", "secrets. Nothing was changed.", TFT_RED);
        return;
    }
    switch (change(pass)) {
        case Change::Done:
            message("Passphrase set. Secrets on", "the card are now encrypted.", TFT_GREEN);
            break;
        case Change::NotStarted:
            message("Could not save it to the card.", "Nothing was changed.", TFT_RED);
            break;
        case Change::Unfinished:
            message("Not every save worked. It is", "finished at the next start.", TFT_YELLOW);
            break;
    }
}

void removePassphrase() {
    if (!confirm("Remove the passphrase?", "Secrets on the card will be", "saved in plain text again."))
        return;
    if (!finishPending() || !holdAll()) {
        message("Could not read the saved", "secrets. Nothing was changed.", TFT_RED);
        return;
    }
    // Save everything in plain text first; the key and its file go only
    // once that worked, so a cut or a failed save loses nothing.
    s_plainSave = true;
    bool saved  = storeAll();
    s_plainSave = false;
    if (!saved || !storage::removeText(kFile)) {
        storeAll();  // back to encrypted where it can
        message("Could not save to the card.", "The passphrase stays on.", TFT_RED);
        return;
    }
    clearAllKeys();
    s_haveFile = false;
    s_state    = State::None;
    message("Passphrase removed.", "", TFT_GREEN);
}

void startOver() {
    if (!confirm("Forgot it? Start over.", "Secrets saved with it can't be", "read; type them again."))
        return;
    // Keep the old file aside (it only holds a salt and a check value).
    if (storage::mount()) {
        if (SD.exists(kFile))
            SD.rename(kFile, sakura_files::freshName("/files_sakura/configs/passphrase_old", ".json"));
        storage::removeText(kFile);  // and any leftover .tmp
        storage::removeText(kNext);
    }
    clearAllKeys();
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

bool encryptOnSave() { return state() == State::Unlocked && !s_plainSave; }

bool encrypt(const std::string &plain, std::string &out) {
    return state() == State::Unlocked && seal(s_key, plain, out);
}

bool decrypt(const std::string &env, std::string &out) {
    if (state() != State::Unlocked) return false;
    return open(s_key, env, out) || (s_haveOld && open(s_oldKey, env, out));
}

void resume() {
    ensureLoaded();
    if (s_pending && !finishPending())
        Serial.println("[secrets] passphrase change still unfinished; retried next start");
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
    writeKeyPair("key", "salt", key, s_file.salt);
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
        ui::footer("Enter choose   Fn+Esc back");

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
