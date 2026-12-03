#include "file_sync.h"

#include <HTTPClient.h>
#include <M5Cardputer.h>
#include <NetworkClientSecure.h>
#include <SD.h>
#include <esp_mac.h>
#include <esp_random.h>
#include <mbedtls/md.h>
#include <time.h>

#include <algorithm>
#include <memory>
#include <new>
#include <vector>

#include "../system/boot_guard.h"
#include "../system/config.h"
#include "../system/github.h"
#include "../system/secret_format.h"
#include "../system/secrets.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/wifi_setup.h"
#include "battery.h"
#include "device_log.h"
#include "file_sync_logic.h"
#include "sakura_files.h"

namespace file_sync {

namespace {

namespace L = file_sync_logic;

constexpr const char *kFile     = "/files_sakura/configs/sync.json";
constexpr const char *kStateDir = "/files_sakura/configs/sync_state";
constexpr const char *kSaltFile = "/files_sakura/configs/sync_state/salt.txt";
constexpr const char *kApi      = "https://api.github.com";

// One sync uploads at most this much and then carries on next time, so a
// backlog does not hold the radio (and the screen) for long.
constexpr uint32_t kMaxBytes = 2UL * 1024 * 1024;
constexpr size_t kMaxFiles   = 100;
// Folders deeper than this under /files_sakura are left out (and the result
// says so): each level is a recursive call on the loop task's small stack.
constexpr int kMaxDepth = 12;

// Automatic sync.
constexpr uint32_t kFirstAutoMs = 5UL * 60 * 1000;   // after boot: let the update check go first
constexpr uint32_t kWifiWaitMs  = 20000;             // a due sync waits this long for Wi-Fi
constexpr uint32_t kRetryMs     = 30UL * 60 * 1000;  // after no Wi-Fi or an error
constexpr uint32_t kBatteryMs   = 10UL * 60 * 1000;  // battery too low: look again
constexpr uint32_t kMoreMs      = 2UL * 60 * 1000;   // more files left after a full sync
constexpr uint32_t kIdleMs      = 60UL * 1000;       // off or not set up: look again

const int kIntervals[] = {15, 30, 60, 120, 240, 480, 1440};

// ------------------------------------------------------------- the config ---

L::Config s_cfg;
bool s_loaded     = false;
bool s_loadedNoSd = false;
bool s_haveFile   = false;  // sync.json is on the card
bool s_fileBad    = false;  // there but not valid JSON: set aside before saving
bool s_readError  = false;  // there but could not be read: never overwrite it

// Fills plain from enc (or notes it is locked). A plain value wins over an
// encrypted one, as in wifi.json; it is encrypted on the next save.
void openSecret(std::string &plain, std::string &enc, bool &locked, bool &plainSeen) {
    locked = false;
    if (!plain.empty() || enc.empty()) {
        enc.clear();
        plainSeen = plainSeen || !plain.empty();
        return;
    }
    if (!secrets::decrypt(enc, plain)) {
        plain.clear();
        locked = true;  // no key yet, or another passphrase: keep it as it is
    }
}

// Encrypted when a passphrase is set, else plain. Locked ones keep the
// encrypted text they had. False if it must be encrypted and that failed:
// then nothing may be written rather than a plain secret.
bool sealSecret(const std::string &plain, std::string &enc, bool locked) {
    if (locked) return true;
    if (!secrets::encryptOnSave() || plain.empty()) {
        enc.clear();
        return true;
    }
    return secrets::encrypt(plain, enc);
}

bool persist() {
    if (!storage::mount() || s_readError) return false;
    if (s_fileBad && SD.exists(kFile)) {
        // Keep a file we could not parse (hand-edited?) instead of overwriting it.
        if (!SD.rename(kFile, sakura_files::freshName("/files_sakura/configs/sync_unreadable", ".json")))
            return false;
        s_fileBad = false;
    }
    std::string repoEnc = s_cfg.repoEnc, tokenEnc = s_cfg.tokenEnc;
    if (!sealSecret(s_cfg.repo, repoEnc, s_cfg.repoLocked) ||
        !sealSecret(s_cfg.token, tokenEnc, s_cfg.tokenLocked))
        return false;
    s_cfg.repoEnc  = repoEnc;
    s_cfg.tokenEnc = tokenEnc;
    if (!storage::writeText(kFile, L::serializeConfig(s_cfg))) return false;
    s_haveFile = true;
    return true;
}

void load() {
    s_cfg        = L::Config();
    s_loaded     = true;
    s_haveFile   = false;
    s_fileBad    = false;
    s_readError  = false;
    s_loadedNoSd = !storage::mount();
    if (s_loadedNoSd) return;
    std::string text;
    storage::ReadResult r = storage::readText(kFile, text);
    if (r == storage::ReadResult::Error) {
        s_readError = true;  // leave the file alone; tried again later
        Serial.println("[sync] sync.json could not be read; not touching it");
        return;
    }
    if (r == storage::ReadResult::Missing) return;
    s_haveFile = true;
    if (!L::parseConfig(text, s_cfg)) {
        s_cfg     = L::Config();
        s_fileBad = true;
        Serial.println("[sync] sync.json is not valid; it is kept aside on the next save");
        return;
    }
    bool plainSeen = false;
    openSecret(s_cfg.repo, s_cfg.repoEnc, s_cfg.repoLocked, plainSeen);
    openSecret(s_cfg.token, s_cfg.tokenEnc, s_cfg.tokenLocked, plainSeen);
    // A plain repo or token (put there on a computer): encrypt it at once,
    // so the plain copy stays on the card as briefly as possible (ADR 0025).
    if (plainSeen && secrets::encryptOnSave()) persist();
}

void ensureLoaded() {
    if (!s_loaded || s_readError || (s_loadedNoSd && storage::mounted())) load();
}

bool configured() {
    return L::validRepo(s_cfg.repo) && !s_cfg.token.empty() && L::validBranch(s_cfg.branch);
}

bool locked() { return s_cfg.repoLocked || s_cfg.tokenLocked; }

// ------------------------------------------------------------ names, ids ---

std::string deviceName() {
    uint8_t mac[6] = {0};
    esp_efuse_mac_get_default(mac);  // burned in at the factory: never changes
    return L::deviceName(mac);
}

// Names the record folder for this repo + branch + folder without saying
// which repo it is: an HMAC with a random salt kept on the card (never
// uploaded). A change of any of the three starts a new record.
std::string targetId() {
    std::string salt;
    if (storage::readText(kSaltFile, salt) != storage::ReadResult::Ok || salt.size() != 32) {
        uint8_t raw[16];
        esp_fill_random(raw, sizeof(raw));
        salt = L::hex(raw, sizeof(raw));
        storage::writeText(kSaltFile, salt);
    }
    std::string msg = s_cfg.repo + "\n" + s_cfg.branch + "\n" + s_cfg.folder;
    uint8_t out[32];
    mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256), (const uint8_t *)salt.data(),
                    salt.size(), (const uint8_t *)msg.data(), msg.size(), out);
    return L::hex(out, 8);
}

// ------------------------------------------------------------- the record ---

struct Record {
    String path;  // Arduino SD path of this folder's record file
    std::vector<L::Entry> entries;
    std::vector<std::pair<uint64_t, std::string>> remotes;  // only names that differ
    uint32_t lines = 0;

    const L::Entry *find(uint64_t name) const {
        for (auto &e : entries)
            if (e.name == name) return &e;
        return nullptr;
    }
    std::string remoteOf(uint64_t name, const std::string &local) const {
        for (auto &r : remotes)
            if (r.first == name) return r.second;
        return local;
    }
};

String recordPath(const std::string &target, const std::string &relDir) {
    char name[24];
    snprintf(name, sizeof(name), "%016llx.txt", (unsigned long long)L::fnv64(relDir));
    return String(kStateDir) + "/" + target.c_str() + "/" + name;
}

// Rewrites the record with only the latest line for each name, once it has
// grown well past that (each sync of a growing log adds a line).
void compact(Record &r) {
    std::vector<uint32_t> keep;
    for (auto &e : r.entries) keep.push_back(e.line);
    std::sort(keep.begin(), keep.end());
    String tmp = r.path + ".tmp";
    File in    = SD.open(r.path, FILE_READ);
    File out   = SD.open(tmp, FILE_WRITE);
    if (!in || !out) {
        if (in) in.close();
        if (out) out.close();
        SD.remove(tmp);
        return;
    }
    uint32_t n = 0, kept = 0;
    bool ok = true;
    while (in.available()) {
        String line = in.readStringUntil('\n');
        bool header = n == 0 && line.startsWith("#");
        if (header || std::binary_search(keep.begin(), keep.end(), n)) {
            ok = ok && out.print(line + "\n") == line.length() + 1;
            if (!header) {
                for (auto &e : r.entries)
                    if (e.line == n) e.line = kept;
            }
            kept++;
        }
        n++;
    }
    in.close();
    out.close();
    // The new file is complete before the old one goes; a cut in between
    // leaves only the .tmp, which loadRecord() moves into place.
    if (!ok || !SD.remove(r.path) || !SD.rename(tmp, r.path)) {
        SD.remove(tmp);
        return;
    }
    r.lines = kept;
}

void loadRecord(const String &path, Record &r) {
    r       = Record();
    r.path  = path;
    String tmp = path + ".tmp";
    if (!SD.exists(path) && SD.exists(tmp)) SD.rename(tmp, path);
    File f = SD.open(path, FILE_READ);
    if (!f) return;
    uint32_t n = 0;
    while (f.available()) {
        String s = f.readStringUntil('\n');
        std::string name, remote;
        L::Entry e;
        if (L::parseRecordLine(s.c_str(), name, e, remote)) {
            e.line = n;
            bool found = false;
            for (auto &old : r.entries)
                if (old.name == e.name) old = e, found = true;
            if (!found) r.entries.push_back(e);
            r.remotes.erase(std::remove_if(r.remotes.begin(), r.remotes.end(),
                                           [&](const std::pair<uint64_t, std::string> &x) {
                                               return x.first == e.name;
                                           }),
                            r.remotes.end());
            if (!remote.empty()) r.remotes.push_back({e.name, remote});
        }
        n++;
    }
    f.close();
    r.lines = n;
    if (r.lines > 2 * r.entries.size() + 32) compact(r);
}

bool appendRecord(const String &path, const std::string &relDir, const std::string &lines) {
    if (lines.empty()) return true;
    int slash = path.lastIndexOf('/');
    storage::makeDirs(path.substring(0, slash).c_str());
    bool fresh = !SD.exists(path);
    File f     = SD.open(path, FILE_APPEND);
    if (!f) return false;
    std::string text = fresh ? "# " + (relDir.empty() ? std::string(".") : relDir) + "\n" + lines : lines;
    bool ok = f.write((const uint8_t *)text.data(), text.size()) == text.size();
    f.close();
    return ok;
}

// ------------------------------------------------------------------- HTTP ---

bool s_cancelled = false;

// Any key stops a sync (the screen says so). Also keeps the boot guard fed.
bool cancelCheck() {
    boot_guard::tick();
    if (ui::pollKey()) s_cancelled = true;
    return s_cancelled;
}

// A request body made of a JSON head, a file's bytes in base64, and a JSON
// tail, read from the card as it is sent: a file never has to fit in RAM.
// Also hashes what it sends (git blob ID), to check against GitHub's.
class BlobBody : public Stream {
   public:
    BlobBody(File &f, uint32_t len) : f_(f), len_(len) {
        head_ = "{\"encoding\":\"base64\",\"content\":\"";
        tail_ = "\"}";
        b64_  = (len + 2) / 3 * 4;
        L::blobStart(sha_, len);
    }
    size_t total() const { return head_.size() + b64_ + tail_.size(); }
    bool failed() const { return stop_; }
    void blobId(uint8_t out[20]) { sha_.finish(out); }

    int available() override { return stop_ ? -1 : (int)(total() - pos_); }
    int read() override {
        char c;
        return readBytes(&c, 1) == 1 ? (uint8_t)c : -1;
    }
    int peek() override { return -1; }
    size_t write(uint8_t) override { return 0; }
    size_t readBytes(char *buf, size_t n) override {
        size_t out = 0;
        size_t h = head_.size(), b = h + b64_, t = b + tail_.size();
        while (out < n && pos_ < t && !stop_) {
            if (pos_ < h) {
                buf[out++] = head_[pos_++];
            } else if (pos_ < b) {
                if (encPos_ == encLen_ && !refill()) {
                    stop_ = true;  // read error or stopped: available() says -1
                    break;
                }
                size_t take = std::min({n - out, encLen_ - encPos_, b - pos_});
                memcpy(buf + out, enc_ + encPos_, take);
                out += take, encPos_ += take, pos_ += take;
            } else {
                buf[out++] = tail_[pos_ - b];
                pos_++;
            }
        }
        return out;
    }

   private:
    bool refill() {
        if (++chunks_ % 4 == 0 && cancelCheck()) return false;
        static uint8_t raw[kRaw];  // static: the loop task's stack is small (one sync at a time)
        size_t want = std::min<size_t>(kRaw, len_ - done_);
        if (!want) return false;
        size_t got = f_.read(raw, want);
        if (got != want) return false;
        sha_.update(raw, got);
        done_ += got;
        static const char *t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        encLen_ = 0;
        for (size_t i = 0; i < got; i += 3) {
            uint32_t v = raw[i] << 16;
            if (i + 1 < got) v |= raw[i + 1] << 8;
            if (i + 2 < got) v |= raw[i + 2];
            enc_[encLen_++] = t[v >> 18];
            enc_[encLen_++] = t[(v >> 12) & 63];
            enc_[encLen_++] = i + 1 < got ? t[(v >> 6) & 63] : '=';
            enc_[encLen_++] = i + 2 < got ? t[v & 63] : '=';
        }
        encPos_ = 0;
        return true;
    }

    static constexpr size_t kRaw = 768;  // a multiple of 3: no padding mid-file
    File &f_;
    uint32_t len_, done_ = 0;
    std::string head_, tail_;
    size_t b64_, pos_ = 0;
    char enc_[kRaw / 3 * 4];
    size_t encLen_ = 0, encPos_ = 0;
    uint32_t chunks_ = 0;
    bool stop_       = false;
    L::Sha1 sha_;
};

// Feeds a response into a TreeScanner as it arrives (writeToStream also
// undoes chunked encoding).
class ScanSink : public Stream {
   public:
    explicit ScanSink(L::TreeScanner &s) : s_(s) {}
    size_t write(uint8_t c) override {
        s_.feed((char)c);
        return 1;
    }
    size_t write(const uint8_t *b, size_t n) override {
        for (size_t i = 0; i < n; i++) s_.feed((char)b[i]);
        return n;
    }
    int available() override { return 0; }
    int read() override { return -1; }
    int peek() override { return -1; }

   private:
    L::TreeScanner &s_;
};

// One connection for the whole sync (keep-alive), with the token.
struct Api {
    NetworkClientSecure client;
    HTTPClient http;
    String repoPath;  // "/repos/owner/name"
    String auth;

    bool begin(const String &path) {
        if (!github::begin(http, client, String(kApi) + path)) return false;
        http.addHeader("Authorization", auth);
        http.addHeader("Accept", "application/vnd.github+json");
        http.addHeader("X-GitHub-Api-Version", "2022-11-28");
        return true;
    }
    int get(const String &path, String &body) {
        if (!begin(path)) return -1;
        int code = http.GET();
        body     = code > 0 ? http.getString() : String();
        http.end();
        return code;
    }
    int send(const char *method, const String &path, const std::string &json, String &body) {
        if (!begin(path)) return -1;
        http.addHeader("Content-Type", "application/json");
        int code = http.sendRequest(method, (uint8_t *)json.data(), json.size());
        body     = code > 0 ? http.getString() : String();
        http.end();
        return code;
    }
};

String describe(int code, const char *what) {
    if (code == 401) return "Token refused (401)";
    if (code == 403) return "Not allowed (403): token rights?";
    if (code == 404) return String(what) + ": not found (404)";
    if (code == 409) return "Repo is empty: add one commit";
    if (code < 0) return String(what) + ": no connection";
    return String(what) + ": HTTP " + code;
}

// ---------------------------------------------------------------- the sync ---

struct Pending {
    String recPath;
    std::string relDir;
    std::string line;
};

struct Run {
    Api api;
    std::string target, root;  // record id; <folder>/<device> in the repo
    String parent, baseTree;
    std::vector<L::TreeItem> items;
    std::vector<Pending> pending;  // record lines, written once the commit is in
    uint32_t bytes = 0;
    bool more      = false;        // stopped at the limit: carry on next time
    bool tooDeep   = false;        // folders below kMaxDepth were left out
    String error;
    bool interactive = false;
};

void status(const String &a, const String &b = "") {
    ui::line(1, a, TFT_WHITE);
    ui::line(2, b, TFT_LIGHTGREY);
}

bool fetchHead(Run &r) {
    String body;
    std::string sha;
    String branch = L::urlEncodePath(s_cfg.branch).c_str();
    int code = r.api.get(r.api.repoPath + "/git/ref/heads/" + branch, body);
    if (code != 200 || !L::jsonString(body.c_str(), {"object", "sha"}, sha)) {
        r.error = code == 404 ? String("Branch or repo not found") : describe(code, "Branch");
        return false;
    }
    r.parent = sha.c_str();
    code     = r.api.get(r.api.repoPath + "/git/commits/" + r.parent, body);
    if (code != 200 || !L::jsonString(body.c_str(), {"tree", "sha"}, sha)) {
        r.error = describe(code, "Commit");
        return false;
    }
    r.baseTree = sha.c_str();
    return true;
}

// What the repo has in one folder (one level), at the commit the sync
// builds on. A folder that is not there yet is empty.
struct Listing {
    bool loaded = false, ok = false;
    struct Item {
        uint64_t name;
        uint32_t size;
        uint8_t sha[8];
    };
    std::vector<Item> items;
    const Item *find(uint64_t n) const {
        for (auto &i : items)
            if (i.name == n) return &i;
        return nullptr;
    }
};

bool loadListing(Run &r, const std::string &remoteDir, Listing &out) {
    out.loaded = true;
    out.items.clear();
    L::TreeScanner scan;
    scan.onItem = [&](const L::TreeItem &it) {
        Listing::Item x;
        x.name = L::fnv64(it.path);
        x.size = it.size;
        L::unhex(it.sha, x.sha, 8);
        out.items.push_back(x);
    };
    String path = r.api.repoPath + "/git/trees/" + r.parent + ":" + L::urlEncodePath(remoteDir).c_str();
    if (!r.api.begin(path)) return false;
    int code = r.api.http.GET();
    if (code == 404) {
        r.api.http.getString();  // drain, keep the connection
        r.api.http.end();
        out.ok = true;
        return true;
    }
    if (code != 200) {
        r.api.http.end();
        r.error = describe(code, "Listing");
        return false;
    }
    ScanSink sink(scan);
    int n = r.api.http.writeToStream(&sink);
    r.api.http.end();
    out.ok = n >= 0;
    if (!out.ok) r.error = "Listing: read failed";
    return out.ok;
}

// Uploads `len` bytes of an open file as a blob. sha: its blob ID (hex).
bool uploadBlob(Run &r, File &f, uint32_t len, std::string &sha) {
    f.seek(0);
    // On the heap: the loop task's stack is small, and TLS needs it.
    std::unique_ptr<BlobBody> holder(new (std::nothrow) BlobBody(f, len));
    if (!holder) {
        r.error = "Out of memory";
        return false;
    }
    BlobBody &body = *holder;
    if (!r.api.begin(r.api.repoPath + "/git/blobs")) return false;
    r.api.http.addHeader("Content-Type", "application/json");
    int code    = r.api.http.sendRequest("POST", &body, body.total());
    String resp = code > 0 ? r.api.http.getString() : String();
    r.api.http.end();
    if (s_cancelled) return false;
    uint8_t mine[20];
    body.blobId(mine);
    if (code != 201 || !L::jsonString(resp.c_str(), {"sha"}, sha)) {
        r.error = body.failed() ? String("SD card read failed") : describe(code, "Upload");
        return false;
    }
    if (sha != L::hex(mine, 20)) {  // what GitHub got is not what was read
        r.error = "Upload changed on the way";
        return false;
    }
    return true;
}

bool uploadText(Run &r, const std::string &text, std::string &sha) {
    std::string json = "{\"encoding\":\"base64\",\"content\":\"" +
                       secret_format::base64(text) + "\"}";
    String resp;
    int code = r.api.send("POST", r.api.repoPath + "/git/blobs", json, resp);
    if (code != 201 || !L::jsonString(resp.c_str(), {"sha"}, sha) || sha != L::blobId(text)) {
        r.error = describe(code, "Upload");
        return false;
    }
    return true;
}

bool full(const Run &r) { return r.items.size() >= kMaxFiles || r.bytes >= kMaxBytes; }

// One file. False stops the whole sync (an error, or stopped by a key).
bool syncFile(Run &r, const std::string &relDir, const String &sdPath, const std::string &name,
              Record &rec, Listing &listing, std::string &sameLines) {
    File f = SD.open(sdPath, FILE_READ);
    if (!f) return true;  // gone since the folder was read
    uint32_t size  = f.size();
    uint32_t mtime = (uint32_t)f.getLastWrite();
    uint64_t h     = L::fnv64(name);
    const L::Entry *e = rec.find(h);
    if (!L::needsHash(e, size, mtime)) {
        f.close();
        return true;
    }
    bool appendOnly = L::isAppendOnly(relDir, name);

    // Append-only logs: up to the last full line (a row being written now
    // waits for the next sync).
    uint32_t len = size;
    if (appendOnly && size) {
        static char tail[512];  // static: the loop task's stack is small
        uint32_t n = std::min<uint32_t>(sizeof(tail), size);
        f.seek(size - n);
        if (f.read((uint8_t *)tail, n) != n) {
            f.close();
            r.error = "SD card read failed";
            return false;
        }
        len = L::cutLength(size, tail, n);
    }

    // No record of it: see what the repo has (a lost or new record).
    L::Remote remote;
    std::string remoteName = e ? rec.remoteOf(h, name) : name;
    if (!e) {
        if (!listing.loaded && !loadListing(r, L::join({r.root, relDir}), listing)) {
            f.close();
            return false;
        }
        if (auto *it = listing.find(h)) {
            remote.exists = true;
            remote.size   = it->size;
            memcpy(remote.sha, it->sha, 8);
        }
    }

    // One pass: the blob ID of what would be uploaded, and of the part that
    // was uploaded before (it must not have changed).
    uint32_t pre = L::prefixToCheck(e, remote, appendOnly);
    bool doPre   = pre > 0 && pre <= len;
    L::Sha1 a, b;
    L::blobStart(a, len);
    if (doPre) L::blobStart(b, pre);
    f.seek(0);
    static uint8_t buf[1024];  // static: the loop task's stack is small
    uint32_t done = 0;
    while (done < len) {
        if (done && done % (32 * 1024) == 0 && cancelCheck()) {  // a big file takes a while
            f.close();
            return false;
        }
        int n = f.read(buf, std::min<uint32_t>(sizeof(buf), len - done));
        if (n <= 0) {
            f.close();
            r.error = "SD card read failed";
            return false;
        }
        a.update(buf, n);
        if (doPre && done < pre) b.update(buf, std::min<uint32_t>(n, pre - done));
        done += n;
    }
    uint8_t fullId[20], preId[20];
    a.finish(fullId);
    bool prefixOk = pre == 0;
    if (doPre) {
        b.finish(preId);
        prefixOk = memcmp(preId, e ? e->sha : remote.sha, 8) == 0;
    }

    L::Action act = L::decide(e, remote, appendOnly, len, fullId, prefixOk);
    if (act == L::Action::Same) {
        f.close();
        // Note the size and time, so it is not read again next time (not
        // when the record already says so: small files are read every time).
        if (!e || e->seenSize != size || e->mtime != mtime)
            sameLines += L::recordLine(name, size, mtime, e ? e->upLen : len, L::hex(fullId, 20),
                                       remoteName);
        return true;
    }
    if (full(r) && !r.items.empty()) {
        f.close();
        r.more = true;
        return true;
    }
    if (act == L::Action::Conflict) {
        if (!listing.loaded && !loadListing(r, L::join({r.root, relDir}), listing)) {
            f.close();
            return false;
        }
        remoteName = L::conflictName(name, [&](const std::string &c) {
            return listing.find(L::fnv64(c)) != nullptr;
        });
        // So the next conflict for this folder in this sync picks another N.
        Listing::Item x{L::fnv64(remoteName), 0, {0}};
        listing.items.push_back(x);
    }

    status("Uploading " + String(L::join({relDir, name}).c_str()),
           String(len / 1024) + " KB  (" + String(r.items.size() + 1) + " this sync)");
    std::string sha;
    bool ok = uploadBlob(r, f, len, sha);
    f.close();
    if (!ok) return false;
    r.items.push_back({L::join({r.root, relDir, remoteName}), sha, len});
    r.bytes += len;
    r.pending.push_back({rec.path, relDir, L::recordLine(name, size, mtime, len, sha, remoteName)});
    return true;
}

// A folder and the folders in it. False stops the whole sync.
bool syncDir(Run &r, const String &sdDir, const std::string &relDir, int depth) {
    if (depth > kMaxDepth) {
        r.tooDeep = true;  // said in the result, never skipped quietly
        return true;
    }
    status("Checking " + String(relDir.empty() ? "/files_sakura" : relDir.c_str()));
    Record rec;
    loadRecord(recordPath(r.target, relDir), rec);
    Listing listing;
    std::string sameLines;
    std::vector<String> subdirs;

    File dir = SD.open(sdDir);
    if (!dir || !dir.isDirectory()) return true;
    bool ok = true;
    for (File e = dir.openNextFile(); e && ok; e = dir.openNextFile()) {
        String name = e.name();
        bool isDir  = e.isDirectory();
        e.close();
        int slash = name.lastIndexOf('/');
        if (slash >= 0) name = name.substring(slash + 1);
        if (L::skipName(name.c_str())) continue;
        if (isDir) {
            // configs/ is not mirrored: only snapshots of chosen files.
            if (!(relDir.empty() && name == "configs")) subdirs.push_back(name);
            continue;
        }
        if (r.more || cancelCheck()) break;
        ok = syncFile(r, relDir, sdDir + "/" + name, name.c_str(), rec, listing, sameLines);
    }
    dir.close();
    appendRecord(rec.path, relDir, sameLines);
    if (!ok || s_cancelled) return false;
    rec     = Record();  // free them before going deeper
    listing = Listing();
    for (auto &d : subdirs) {
        if (r.more) break;
        if (!syncDir(r, sdDir + "/" + d, L::join({relDir, d.c_str()}), depth + 1)) return false;
    }
    return true;
}

// Snapshots of the settings files that may leave the card, without plain
// secrets, each time one changed.
bool syncConfigs(Run &r) {
    Record rec;
    loadRecord(recordPath(r.target, "configs"), rec);
    std::string snap;
    time_t now = time(nullptr);
    for (auto &c : L::uploadedConfigs()) {
        if (r.more || cancelCheck()) break;
        std::string text, copy;
        String path = String(sakura_files::kConfigs) + "/" + c.name;
        if (storage::readText(path.c_str(), text) != storage::ReadResult::Ok) continue;
        if (!c.redact(text, copy)) continue;  // cannot be parsed, so cannot be cleaned
        std::string id    = L::blobId(copy);
        const L::Entry *e = rec.find(L::fnv64(c.name));
        uint8_t id8[8];
        L::unhex(id, id8, 8);
        if (e && memcmp(e->sha, id8, 8) == 0) continue;
        if (snap.empty())
            snap = L::snapshotDir(sakura_files::bootNumber(), now > 1700000000 ? (int64_t)now : 0);
        status("Uploading configs/" + String(c.name));
        std::string sha;
        if (!uploadText(r, copy, sha)) return false;
        std::string remote = snap + "/" + c.name;
        r.items.push_back({L::join({r.root, "configs", remote}), sha, (uint32_t)copy.size()});
        r.pending.push_back({rec.path, "configs",
                             L::recordLine(c.name, copy.size(), 0, copy.size(), sha, remote)});
    }
    return true;
}

// One commit with every uploaded file, on top of the branch. If someone
// else pushed meanwhile, build again on their commit (never forced).
bool commit(Run &r) {
    String body;
    for (int attempt = 0; attempt < 3; attempt++) {
        if (attempt && !fetchHead(r)) return false;
        status("Saving the commit...");
        std::string tree, made;
        int code = r.api.send("POST", r.api.repoPath + "/git/trees", L::treeBody(r.baseTree.c_str(), r.items), body);
        if (code != 201 || !L::jsonString(body.c_str(), {"sha"}, tree)) {
            r.error = describe(code, "Tree");
            return false;
        }
        if (tree == r.baseTree.c_str()) return true;  // the repo already had all of it
        char msg[96];
        snprintf(msg, sizeof(msg), "Sync %s boot %05u: %u file%s", deviceName().c_str(),
                 (unsigned)sakura_files::bootNumber(), (unsigned)r.items.size(),
                 r.items.size() == 1 ? "" : "s");
        code = r.api.send("POST", r.api.repoPath + "/git/commits",
                          L::commitBody(msg, tree, r.parent.c_str()), body);
        if (code != 201 || !L::jsonString(body.c_str(), {"sha"}, made)) {
            r.error = describe(code, "Commit");
            return false;
        }
        // Last chance to stop: after this the commit is on the branch.
        if (cancelCheck()) return false;
        code = r.api.send("PATCH", r.api.repoPath + "/git/refs/heads/" + L::urlEncodePath(s_cfg.branch).c_str(),
                          L::refBody(made), body);
        if (code == 200) return true;
        if (code != 422 && code != 409) {
            r.error = describe(code, "Branch update");
            return false;
        }
    }
    r.error = "Branch kept moving; try later";
    return false;
}

struct Outcome {
    bool ran = false, ok = false, more = false;
    unsigned files = 0;
    uint32_t bytes = 0;
    String message;
    int64_t utc = 0;
};
Outcome s_last;

Outcome runSync(bool interactive) {
    Outcome o;
    o.ran = true;
    ensureLoaded();
    s_cancelled = false;
    ui::screen("File sync");
    ui::line(0, deviceName().c_str(), TFT_DARKGREY);
    ui::footer("Any key: stop");
    if (!configured()) {
        o.message = locked() ? "Locked: unlock the passphrase" : "Set the repo and token first";
        return o;
    }
    if (!storage::mount()) {
        o.message = "No SD card";
        return o;
    }
    if (!wifi_setup::isConnected()) {
        o.message = "No Wi-Fi";
        return o;
    }

    Run *rp = new (std::nothrow) Run;  // the TLS state is big: keep it off the stack
    if (!rp) {
        o.message = "Out of memory";
        return o;
    }
    Run &r       = *rp;
    r.interactive = interactive;
    r.api.repoPath = String("/repos/") + s_cfg.repo.c_str();
    r.api.auth     = String("Bearer ") + s_cfg.token.c_str();
    r.target       = targetId();
    r.root         = L::join({s_cfg.folder, deviceName()});

    status("Connecting to GitHub...");
    bool ok = fetchHead(r) && syncDir(r, sakura_files::kRoot, "", 0) && syncConfigs(r);
    if (ok && !s_cancelled && !r.items.empty()) ok = commit(r);
    if (ok && !s_cancelled) {
        // Only now is it in the repo: note it, so it is not sent again.
        for (auto &p : r.pending) appendRecord(p.recPath, p.relDir, p.line);
    }
    o.ok    = ok && !s_cancelled;
    o.more  = r.more;
    o.files = r.items.size();
    o.bytes = r.bytes;
    if (s_cancelled) o.message = "Stopped";
    else if (!ok) o.message = r.error.length() ? r.error : String("Failed");
    else if (!o.files) o.message = "Up to date";
    else o.message = String(o.files) + " file" + (o.files == 1 ? "" : "s") + " sent" + (o.more ? ", more next time" : "");
    if (ok && r.tooDeep) o.message += "; folders too deep skipped";
    delete rp;
    return o;
}

Outcome runWithScreen(bool interactive) {
    device_log::setActivity("file sync");
    Outcome o = runSync(interactive);
    time_t now = time(nullptr);
    o.utc      = now > 1700000000 ? (int64_t)now : 0;
    s_last     = o;
    Serial.printf("[sync] %s\n", o.message.c_str());
    ui::line(3, o.message, o.ok ? TFT_GREEN : TFT_RED);
    ui::footer("Any key to continue");
    ui::waitForKey(interactive ? 8000 : 2500);
    device_log::setActivity("launcher");
    return o;
}

// ------------------------------------------------------------ scheduling ---

uint32_t s_nextMs      = 0;
bool s_waiting         = false;
uint32_t s_waitStartMs = 0;

void scheduleIn(uint32_t ms) {
    s_nextMs = millis() + ms;
    if (!s_nextMs) s_nextMs = 1;
}

bool due() { return s_nextMs && (int32_t)(millis() - s_nextMs) >= 0; }

bool batteryOk() {
    battery::State st = battery::state();
    return L::batteryAllowsAuto(st.phase == battery::Phase::High, st.charging, st.noBatt);
}

bool autoReady() {
    return s_loaded && s_cfg.autoSync && configured() && !boot_guard::isPendingVerify() &&
           batteryOk();
}

// ---------------------------------------------------------------- screens ---

void message(const String &a, const String &b, uint16_t color) {
    ui::screen("File sync");
    ui::line(0, a, color);
    if (b.length()) ui::line(1, b, color);
    ui::footer("Any key to continue");
    ui::waitForKey(5000);
}

String secretLabel(const std::string &plain, bool isLocked, bool show) {
    if (isLocked) return "(locked)";
    if (plain.empty()) return "(not set)";
    return show ? String(plain.c_str()) : String("set");
}

String lastLine() {
    if (!s_last.ran) return "Not synced since start";
    return "Last: " + s_last.message;
}

// secret: the repo or the token was just typed (say if it is saved plain).
void save(bool secret = false) {
    if (!persist()) {
        message("Could not save sync.json.", "Check the SD card.", TFT_RED);
        return;
    }
    if (secret && secrets::state() != secrets::State::Unlocked)
        message("Saved in plain text: set or", "unlock the device passphrase.", TFT_YELLOW);
}

void editRepo() {
    String v = s_cfg.repo.c_str();
    if (!ui::prompt("File sync", "Repo (owner/name):", v, false)) return;
    v.trim();
    if (!L::validRepo(v.c_str())) {
        message("Not a repo name.", "Use owner/name.", TFT_RED);
        return;
    }
    s_cfg.repo       = v.c_str();
    s_cfg.repoEnc    = "";
    s_cfg.repoLocked = false;
    save(true);
}

void editToken() {
    String v;
    if (!ui::promptSecret("File sync", "GitHub token:", v)) return;
    v.trim();
    if (!v.length()) return;
    s_cfg.token       = v.c_str();
    s_cfg.tokenEnc    = "";
    s_cfg.tokenLocked = false;
    save(true);
}

void editBranch() {
    String v = s_cfg.branch.c_str();
    if (!ui::prompt("File sync", "Branch:", v, false)) return;
    v.trim();
    if (!L::validBranch(v.c_str())) {
        message("Not a branch name.", "", TFT_RED);
        return;
    }
    s_cfg.branch = v.c_str();
    save();
}

void editFolder() {
    String v = s_cfg.folder.c_str();
    if (!ui::prompt("File sync", "Folder in the repo (empty: top):", v, false)) return;
    std::string clean;
    if (!L::cleanFolder(v.c_str(), clean)) {
        message("Not a folder name.", "Letters, digits, - _ . / only.", TFT_RED);
        return;
    }
    s_cfg.folder = clean;
    save();
}

void nextInterval() {
    int n = sizeof(kIntervals) / sizeof(kIntervals[0]), k = 0;
    while (k < n && kIntervals[k] <= s_cfg.intervalMin) k++;
    s_cfg.intervalMin = kIntervals[k % n];
    save();
}

String intervalLabel(int min) {
    return min % 60 == 0 ? String(min / 60) + " h" : String(min) + " min";
}

void syncNow() {
    if (locked() && !secrets::unlockPrompt()) return;
    ensureLoaded();
    if (!configured()) {
        message("Set the repo and the token", "first.", TFT_YELLOW);
        return;
    }
    if (!wifi_setup::isConnected() && !wifi_setup::connect(true)) {
        message("No Wi-Fi.", "", TFT_RED);
        return;
    }
    Outcome o = runWithScreen(true);
    scheduleIn(o.more ? kMoreMs : (uint32_t)s_cfg.intervalMin * 60000UL);
}

}  // namespace

void begin() {
    ensureLoaded();
    scheduleIn(kFirstAutoMs);
}

bool wantsWifi() { return autoReady() && due(); }

bool tick() {
    if (!due()) return false;
    ensureLoaded();
    if (!s_cfg.autoSync || !configured()) {
        s_waiting = false;
        scheduleIn(kIdleMs);
        return false;
    }
    if (boot_guard::isPendingVerify() || !batteryOk()) {
        s_waiting = false;
        scheduleIn(kBatteryMs);
        return false;
    }
    if (!wifi_setup::isConnected()) {
        // Wait for Wi-Fi in the background, turning it on if it is off; the
        // home screen keeps running meanwhile.
        if (!s_waiting) {
            s_waiting     = true;
            s_waitStartMs = millis();
            if (!wifi_setup::start()) {  // no saved network
                s_waiting = false;
                scheduleIn(kRetryMs);
                return false;
            }
        }
        if (!wifi_setup::isOn()) {
            wifi_setup::start();
            s_waitStartMs = millis();
            return false;
        }
        if (millis() - s_waitStartMs < kWifiWaitMs) return false;
        s_waiting = false;
        scheduleIn(kRetryMs);
        return false;
    }
    s_waiting = false;
    Outcome o = runWithScreen(false);
    scheduleIn(o.ok ? (o.more ? kMoreMs : (uint32_t)s_cfg.intervalMin * 60000UL) : kRetryMs);
    return true;
}

void settings() {
    load();  // the card may have changed (edited on a computer)
    int sel = 0, scroll = 0;
    constexpr int kRows = 4;
    while (true) {
        std::vector<String> items = {
            "Sync now",
            String("Automatic: ") + (s_cfg.autoSync ? "on" : "off"),
            "Every: " + intervalLabel(s_cfg.intervalMin),
            "Repo: " + secretLabel(s_cfg.repo, s_cfg.repoLocked, true),
            "Token: " + secretLabel(s_cfg.token, s_cfg.tokenLocked, false),
            "Branch: " + String(s_cfg.branch.c_str()),
            "Folder: " + (s_cfg.folder.empty() ? String("(top)") : String(s_cfg.folder.c_str())),
        };
        int n = items.size();
        sel   = constrain(sel, 0, n - 1);
        if (sel < scroll) scroll = sel;
        if (sel >= scroll + kRows) scroll = sel - kRows + 1;
        ui::screen("File sync  " + String(deviceName().c_str()));
        ui::line(0, s_readError ? String("sync.json can't be read") : lastLine(),
                 s_readError ? TFT_RED : TFT_LIGHTGREY);
        for (int i = 0; i < kRows && scroll + i < n; i++) {
            int k = scroll + i;
            ui::line(1 + i, (k == sel ? "> " : "  ") + items[k], k == sel ? TFT_CYAN : TFT_WHITE);
        }
        ui::footer("Enter choose   Fn+Esc back");

        while (!ui::pollKey()) delay(10);
        auto &kb = M5Cardputer.Keyboard;
        auto ks  = kb.keysState();
        if (ui::isEscape(ks) || kb.isKeyPressed('`') || ks.del) return;
        if (ks.up || kb.isKeyPressed(';')) sel = (sel + n - 1) % n;
        else if (ks.down || kb.isKeyPressed('.')) sel = (sel + 1) % n;
        else if (ks.enter) {
            switch (sel) {
                case 0: syncNow(); break;
                case 1:
                    s_cfg.autoSync = !s_cfg.autoSync;
                    save();
                    if (s_cfg.autoSync) scheduleIn(kIdleMs);
                    break;
                case 2: nextInterval(); break;
                case 3: editRepo(); break;
                case 4: editToken(); break;
                case 5: editBranch(); break;
                case 6: editFolder(); break;
            }
        }
    }
}

bool holdSecrets() {
    ensureLoaded();
    return !s_readError;  // a file we could not read cannot be re-encrypted
}

bool storeSecrets() {
    if (!s_haveFile && s_cfg.repo.empty() && s_cfg.token.empty()) return true;  // nothing to save
    return persist();
}

void reloadSecrets() { load(); }

}  // namespace file_sync
