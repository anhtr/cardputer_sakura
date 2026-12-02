// The parts of file sync (file_sync.h, ADR 0025) that need no device: the
// sync.json format, the copies of settings files that are uploaded (no plain
// secrets), the upload record, git blob IDs, and what to do with each file.
// Plain C++ (no Arduino), so tests/test_file_sync.py runs it on the host.
#pragma once
#include <ctype.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <functional>
#include <string>
#include <vector>

#include "../system/json_lite.h"
#include "../system/wifi_list.h"

namespace file_sync_logic {

// ------------------------------------------------------------------ SHA-1 ---
// For git blob IDs: SHA-1 of "blob <size>\0" followed by the bytes.

struct Sha1 {
    uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
    uint8_t buf[64];
    size_t used    = 0;
    uint64_t total = 0;

    static uint32_t rol(uint32_t v, int n) { return (v << n) | (v >> (32 - n)); }

    void block(const uint8_t *p) {
        uint32_t w[80];
        for (int i = 0; i < 16; i++)
            w[i] = (uint32_t)p[i * 4] << 24 | (uint32_t)p[i * 4 + 1] << 16 |
                   (uint32_t)p[i * 4 + 2] << 8 | p[i * 4 + 3];
        for (int i = 16; i < 80; i++) w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
        for (int i = 0; i < 80; i++) {
            uint32_t f, k;
            if (i < 20) f = (b & c) | (~b & d), k = 0x5A827999;
            else if (i < 40) f = b ^ c ^ d, k = 0x6ED9EBA1;
            else if (i < 60) f = (b & c) | (b & d) | (c & d), k = 0x8F1BBCDC;
            else f = b ^ c ^ d, k = 0xCA62C1D6;
            uint32_t t = rol(a, 5) + f + e + k + w[i];
            e = d, d = c, c = rol(b, 30), b = a, a = t;
        }
        h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e;
    }

    void update(const void *data, size_t n) {
        const uint8_t *p = (const uint8_t *)data;
        total += n;
        while (n) {
            size_t take = 64 - used < n ? 64 - used : n;
            memcpy(buf + used, p, take);
            used += take, p += take, n -= take;
            if (used == 64) block(buf), used = 0;
        }
    }

    void finish(uint8_t out[20]) {
        uint64_t bits = total * 8;
        uint8_t pad   = 0x80;
        update(&pad, 1);
        pad = 0;
        while (used != 56) update(&pad, 1);
        uint8_t len[8];
        for (int i = 0; i < 8; i++) len[i] = (uint8_t)(bits >> (56 - 8 * i));
        update(len, 8);
        for (int i = 0; i < 5; i++)
            for (int j = 0; j < 4; j++) out[i * 4 + j] = (uint8_t)(h[i] >> (24 - 8 * j));
    }
};

// Starts a git blob ID for `size` bytes of content.
inline void blobStart(Sha1 &s, uint32_t size) {
    std::string head = "blob " + std::to_string(size);
    s.update(head.data(), head.size() + 1);  // with the '\0'
}

inline std::string hex(const uint8_t *p, size_t n) {
    static const char *d = "0123456789abcdef";
    std::string out;
    for (size_t i = 0; i < n; i++) out += d[p[i] >> 4], out += d[p[i] & 15];
    return out;
}

// The blob ID (40 hex characters) of a whole text.
inline std::string blobId(const std::string &text) {
    Sha1 s;
    blobStart(s, (uint32_t)text.size());
    s.update(text.data(), text.size());
    uint8_t out[20];
    s.finish(out);
    return hex(out, 20);
}

// ------------------------------------------------------------ the config ---
// /files_sakura/configs/sync.json:
//   {"repo_enc": "v1:...", "token_enc": "v1:...", "branch": "main",
//    "folder": "cardputer", "auto": false, "interval_min": 60}
// "repo" and "token" may be plain ("repo", "token") until a device
// passphrase is set; then they are saved encrypted (ADR 0019).

constexpr int kDefaultIntervalMin = 60;
constexpr int kMinIntervalMin     = 15;
constexpr int kMaxIntervalMin     = 24 * 60;

struct Config {
    std::string repo, repoEnc;    // "owner/name", plain once known; as in the file
    std::string token, tokenEnc;  // the same for the token
    bool repoLocked  = false;     // repoEnc could not be decrypted yet
    bool tokenLocked = false;
    std::string branch = "main";
    std::string folder;           // inside the repo, no leading or trailing '/'
    bool autoSync   = false;
    int intervalMin = kDefaultIntervalMin;
};

// A JSON number that is a whole number from 0 to 4294967295. False if the
// value is anything else (a larger number, a fraction, a negative number).
inline bool parseU32(json_lite::Parser &p, uint32_t &out) {
    p.ws();
    const std::string &s = p.s;
    size_t i = p.i;
    if (i >= s.size() || s[i] < '0' || s[i] > '9') return false;
    uint64_t v = 0;
    while (i < s.size() && s[i] >= '0' && s[i] <= '9') {
        v = v * 10 + (uint64_t)(s[i] - '0');
        if (v > 0xFFFFFFFFULL) return false;
        i++;
    }
    if (i < s.size() && (s[i] == '.' || s[i] == 'e' || s[i] == 'E')) return false;
    p.i = i;
    out = (uint32_t)v;
    return true;
}

// False, leaving defaults, if the text is not a JSON object. Unknown keys and
// values of the wrong type are skipped.
inline bool parseConfig(const std::string &text, Config &c) {
    c = Config();
    json_lite::Parser p(text);
    if (!p.eat('{')) return false;
    if (!p.eat('}')) {
        do {
            std::string k;
            if (!p.str(k) || !p.eat(':')) return false;
            p.ws();
            char t   = p.i < p.s.size() ? p.s[p.i] : 0;
            bool str = t == '"';
            if (k == "repo" && str) {
                if (!p.str(c.repo)) return false;
            } else if (k == "repo_enc" && str) {
                if (!p.str(c.repoEnc)) return false;
            } else if (k == "token" && str) {
                if (!p.str(c.token)) return false;
            } else if (k == "token_enc" && str) {
                if (!p.str(c.tokenEnc)) return false;
            } else if (k == "branch" && str) {
                if (!p.str(c.branch)) return false;
            } else if (k == "folder" && str) {
                if (!p.str(c.folder)) return false;
            } else if (k == "auto" && (t == 't' || t == 'f')) {
                c.autoSync = p.word("true");
                if (!c.autoSync && !p.word("false")) return false;
            } else if (k == "interval_min" && t >= '0' && t <= '9') {
                uint32_t v = 0;
                if (!parseU32(p, v)) return false;
                c.intervalMin = v > (uint32_t)kMaxIntervalMin ? kMaxIntervalMin : (int)v;
            } else if (!p.skip()) {
                return false;
            }
        } while (p.eat(','));
        if (!p.eat('}')) return false;
    }
    p.ws();
    if (p.i != text.size()) return false;
    if (c.branch.empty()) c.branch = "main";
    if (c.intervalMin < kMinIntervalMin) c.intervalMin = kMinIntervalMin;
    if (c.intervalMin > kMaxIntervalMin) c.intervalMin = kMaxIntervalMin;
    return true;
}

// One secret: encrypted if it has been (the caller fills `enc` before saving
// when a passphrase is set), else plain. With `plainToo` false a plain one is
// left out (the copy that is uploaded).
inline void secretField(std::string &out, const char *name, const std::string &plain,
                        const std::string &enc, bool plainToo) {
    if (!enc.empty()) {
        out += "  \"" + std::string(name) + "_enc\": ";
        json_lite::quote(out, enc);
        out += ",\n";
    } else if (plainToo && !plain.empty()) {
        out += "  \"" + std::string(name) + "\": ";
        json_lite::quote(out, plain);
        out += ",\n";
    }
}

inline std::string serializeConfig(const Config &c, bool plainSecrets = true) {
    std::string out = "{\n";
    secretField(out, "repo", c.repo, c.repoEnc, plainSecrets);
    secretField(out, "token", c.token, c.tokenEnc, plainSecrets);
    out += "  \"branch\": ";
    json_lite::quote(out, c.branch);
    out += ",\n  \"folder\": ";
    json_lite::quote(out, c.folder);
    out += ",\n  \"auto\": ";
    out += c.autoSync ? "true" : "false";
    out += ",\n  \"interval_min\": " + std::to_string(c.intervalMin) + "\n}\n";
    return out;
}

// --------------------------------------------- uploaded copies of configs ---
// Only these settings files are uploaded, as copies that keep encrypted
// secrets and leave plain ones out. Anything else in configs/ (the
// passphrase's salt and check, unreadable files, the upload record) stays
// on the card.

// The copy of sync.json to upload, or false if it cannot be parsed.
inline bool redactSyncJson(const std::string &text, std::string &out) {
    Config c;
    if (!parseConfig(text, c)) return false;
    out = serializeConfig(c, false);
    return true;
}

// The copy of wifi.json to upload: every network's name, and its password
// only when it is encrypted. False if it cannot be parsed.
inline bool redactWifiJson(const std::string &text, std::string &out) {
    std::vector<wifi_list::Network> list;
    if (!wifi_list::parse(text, list)) return false;
    out = "{\n  \"networks\": [";
    for (size_t k = 0; k < list.size(); k++) {
        out += k ? ",\n    {\"ssid\": " : "\n    {\"ssid\": ";
        json_lite::quote(out, list[k].ssid);
        if (!list[k].passEnc.empty() && list[k].pass.empty()) {
            out += ", \"password_enc\": ";
            json_lite::quote(out, list[k].passEnc);
        }
        out += "}";
    }
    out += list.empty() ? "]\n}\n" : "\n  ]\n}\n";
    return true;
}

// The copy of favorites.txt or recent.txt (ADR 0029) to upload: one app
// folder name per line. Only lines that are a valid app folder name
// (letters, digits, '-', '_') are kept, so nothing else on the card can leave
// through it. An empty list is still a valid file.
inline bool copyAppList(const std::string &text, std::string &out) {
    out.clear();
    size_t i = 0;
    while (i <= text.size()) {
        size_t e = text.find('\n', i);
        if (e == std::string::npos) e = text.size();
        std::string line = text.substr(i, e - i);
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
        bool ok = !line.empty();
        for (char c : line)
            if (!(isalnum((unsigned char)c) || c == '-' || c == '_')) ok = false;
        if (ok) out += line + "\n";
        i = e + 1;
    }
    return true;
}

struct ConfigFile {
    const char *name;
    bool (*redact)(const std::string &, std::string &);
};
inline const std::vector<ConfigFile> &uploadedConfigs() {
    static const std::vector<ConfigFile> list = {
        {"wifi.json", redactWifiJson},
        {"sync.json", redactSyncJson},
        {"favorites.txt", copyAppList},
        {"recent.txt", copyAppList},
    };
    return list;
}

// ------------------------------------------------------------ names, paths ---

// "cp-" + the last 3 bytes of the factory MAC (eFuse), e.g. "cp-a1b2c3".
inline std::string deviceName(const uint8_t mac[6]) {
    return "cp-" + hex(mac + 3, 3);
}

inline bool validRepo(const std::string &r) {
    size_t slash = r.find('/');
    if (slash == std::string::npos || slash == 0 || slash + 1 >= r.size()) return false;
    if (r.find('/', slash + 1) != std::string::npos) return false;
    for (char c : r)
        if (!(isalnum((unsigned char)c) || c == '-' || c == '_' || c == '.' || c == '/'))
            return false;
    return true;
}

inline bool validBranch(const std::string &b) {
    if (b.empty() || b[0] == '/' || b.back() == '/' || b.find("..") != std::string::npos)
        return false;
    for (char c : b)
        if (!(isalnum((unsigned char)c) || c == '-' || c == '_' || c == '.' || c == '/'))
            return false;
    return true;
}

// Cleans a folder typed by the user: no leading, trailing or doubled '/'.
// False for "." or ".." parts or characters other than letters, digits,
// '-', '_', '.', ' ' and '/'.
inline bool cleanFolder(const std::string &in, std::string &out) {
    out.clear();
    std::string part;
    auto flush = [&]() -> bool {
        if (part.empty()) return true;
        if (part == "." || part == "..") return false;
        if (!out.empty()) out += '/';
        out += part;
        part.clear();
        return true;
    };
    for (char c : in) {
        if (c == '/') {
            if (!flush()) return false;
        } else if (isalnum((unsigned char)c) || c == '-' || c == '_' || c == '.' || c == ' ') {
            part += c;
        } else {
            return false;
        }
    }
    return flush();
}

// Joins path parts with '/', skipping empty ones.
inline std::string join(std::initializer_list<std::string> parts) {
    std::string out;
    for (auto &p : parts) {
        if (p.empty()) continue;
        if (!out.empty()) out += '/';
        out += p;
    }
    return out;
}

// For a URL path: letters, digits, "-._~/" as they are, the rest %XX.
inline std::string urlEncodePath(const std::string &s) {
    static const char *d = "0123456789ABCDEF";
    std::string out;
    for (unsigned char c : s) {
        if (isalnum(c) || c == '-' || c == '.' || c == '_' || c == '~' || c == '/') {
            out += (char)c;
        } else {
            out += '%';
            out += d[c >> 4];
            out += d[c & 15];
        }
    }
    return out;
}

// Files under logs/ that end in .csv are append-only: written once and then
// only added to (ADR 0014, 0021, 0022). Their unfinished last line is never
// uploaded, and a change to what was already uploaded is a conflict.
inline bool isAppendOnly(const std::string &relDir, const std::string &name) {
    bool inLogs = relDir == "logs" || relDir.compare(0, 5, "logs/") == 0;
    return inLogs && name.size() > 4 && name.compare(name.size() - 4, 4, ".csv") == 0;
}

// Leftovers of a safe save (storage::writeText) are never uploaded.
inline bool skipName(const std::string &name) {
    return name.empty() || name[0] == '.' ||
           (name.size() > 4 && name.compare(name.size() - 4, 4, ".tmp") == 0);
}

// How much of an append-only file to upload: up to its last '\n'. `tail` is
// the last `tailLen` bytes of the first `size` bytes. With no '\n' in the
// tail, the whole size (a file that never had one, or one long line).
inline uint32_t cutLength(uint32_t size, const char *tail, uint32_t tailLen) {
    for (uint32_t i = tailLen; i > 0; i--)
        if (tail[i - 1] == '\n') return size - tailLen + i;
    return size;
}

// "<stem>_conflict_<N><ext>", the smallest N >= 1 for which taken() is false.
inline std::string conflictName(const std::string &name,
                                const std::function<bool(const std::string &)> &taken) {
    size_t dot      = name.rfind('.');
    std::string stem = dot == std::string::npos || dot == 0 ? name : name.substr(0, dot);
    std::string ext  = dot == std::string::npos || dot == 0 ? "" : name.substr(dot);
    for (int n = 1;; n++) {
        std::string c = stem + "_conflict_" + std::to_string(n) + ext;
        if (!taken(c)) return c;
    }
}

// The folder for a config snapshot: "<boot, 5 digits>_<UTC>" or
// "<boot>_nodate" before the clock is set. utc: seconds since 1970, or 0.
inline std::string snapshotDir(uint32_t boot, int64_t utc) {
    char b[8];
    snprintf(b, sizeof(b), "%05u", (unsigned)boot);
    if (utc <= 0) return std::string(b) + "_nodate";
    // Civil date from days since 1970 (Howard Hinnant's algorithm).
    int64_t days = utc / 86400, secs = utc % 86400;
    days += 719468;
    int64_t era = days / 146097;
    unsigned doe = (unsigned)(days - era * 146097);
    unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    int64_t y    = (int64_t)yoe + era * 400;
    unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    unsigned mp  = (5 * doy + 2) / 153;
    unsigned d   = doy - (153 * mp + 2) / 5 + 1;
    unsigned m   = mp < 10 ? mp + 3 : mp - 9;
    if (m <= 2) y++;
    char out[40];
    snprintf(out, sizeof(out), "%s_%04d-%02u-%02uT%02d%02d%02dZ", b, (int)y, m, d,
             (int)(secs / 3600), (int)(secs / 60 % 60), (int)(secs % 60));
    return out;
}

// --------------------------------------------------------- the record ---
// One file per local folder, under configs/sync_state/<target>/, one line
// per upload, appended; a later line for the same name replaces an earlier
// one:
//   <name> TAB <seen size> TAB <seen mtime> TAB <uploaded length> TAB
//   <blob ID of what was uploaded> TAB <name in the repo, if not the same>

inline uint64_t fnv64(const std::string &s) {
    uint64_t h = 1469598103934665603ULL;
    for (unsigned char c : s) h = (h ^ c) * 1099511628211ULL;
    return h;
}

struct Entry {
    uint64_t name = 0;  // fnv64 of the file name
    uint32_t seenSize = 0, mtime = 0, upLen = 0;
    uint8_t sha[8] = {0};  // first 8 bytes of the uploaded blob ID
    uint32_t line  = 0;    // the line it came from (for compacting)
};

inline bool unhex(const std::string &s, uint8_t *out, size_t n) {
    if (s.size() < n * 2) return false;
    for (size_t i = 0; i < n * 2; i++) {
        char c = s[i];
        int v  = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
        if (v < 0) return false;
        if (i % 2 == 0) out[i / 2] = (uint8_t)(v << 4);
        else out[i / 2] |= (uint8_t)v;
    }
    return true;
}

inline std::string recordLine(const std::string &name, uint32_t seenSize, uint32_t mtime,
                              uint32_t upLen, const std::string &blob, const std::string &remote) {
    std::string out = name + "\t" + std::to_string(seenSize) + "\t" + std::to_string(mtime) + "\t" +
                      std::to_string(upLen) + "\t" + blob;
    if (!remote.empty() && remote != name) out += "\t" + remote;
    return out + "\n";
}

// Parses a line (without its '\n'). False for a comment or a bad line.
inline bool parseRecordLine(const std::string &line, std::string &name, Entry &e,
                            std::string &remote) {
    if (line.empty() || line[0] == '#') return false;
    std::vector<std::string> f;
    size_t start = 0;
    while (true) {
        size_t tab = line.find('\t', start);
        f.push_back(line.substr(start, tab == std::string::npos ? std::string::npos : tab - start));
        if (tab == std::string::npos) break;
        start = tab + 1;
    }
    if (f.size() < 5 || f[0].empty() || f[4].size() != 40) return false;
    for (int k = 1; k <= 3; k++) {
        if (f[k].empty() || f[k].size() > 10) return false;
        for (char c : f[k])
            if (c < '0' || c > '9') return false;
    }
    name = f[0];
    e    = Entry();
    e.name     = fnv64(name);
    e.seenSize = (uint32_t)std::stoul(f[1]);
    e.mtime    = (uint32_t)std::stoul(f[2]);
    e.upLen    = (uint32_t)std::stoul(f[3]);
    if (!unhex(f[4], e.sha, 8)) return false;
    remote = f.size() > 5 ? f[5] : "";
    return true;
}

// ------------------------------------------------------------ decisions ---

// Whether a file must be read: always unless the record has it at this size
// and modified time and it is not small (the modified time means nothing
// before the clock is set, so small files are always checked).
constexpr uint32_t kAlwaysHashBelow = 4096;
inline bool needsHash(const Entry *rec, uint32_t size, uint32_t mtime) {
    return !rec || rec->seenSize != size || rec->mtime != mtime || size < kAlwaysHashBelow;
}

// What is known about the file in the repo when there is no record of it.
struct Remote {
    bool exists   = false;
    uint32_t size = 0;
    uint8_t sha[8] = {0};
};

// Which earlier upload the local file must still begin with: the length to
// hash for the check, 0 for none.
inline uint32_t prefixToCheck(const Entry *rec, const Remote &remote, bool appendOnly) {
    if (!appendOnly) return 0;
    if (rec) return rec->upLen;
    return remote.exists ? remote.size : 0;
}

enum class Action {
    Same,      // what is in the repo is this already: only note it in the record
    Upload,    // upload it to its name in the repo (new, grown or changed)
    Conflict,  // what was uploaded changed: upload under a new name
};

// len: what would be uploaded (after the line cut); full: its blob ID (8
// bytes); prefixOk: the first prefixToCheck() bytes have the blob ID of that
// earlier upload (ignored when prefixToCheck() is 0).
inline Action decide(const Entry *rec, const Remote &remote, bool appendOnly, uint32_t len,
                     const uint8_t full[8], bool prefixOk) {
    const uint8_t *known = rec ? rec->sha : remote.exists ? remote.sha : nullptr;
    if (known && memcmp(known, full, 8) == 0) return Action::Same;
    if (!known || !appendOnly) return Action::Upload;  // rewritten in place: replace it
    uint32_t before = rec ? rec->upLen : remote.size;
    return len >= before && prefixOk ? Action::Upload : Action::Conflict;
}

// Automatic sync only with the battery above 50% (the High phase, ADR 0013)
// or on USB power.
inline bool batteryAllowsAuto(bool high, bool charging, bool noBattery) {
    return high || charging || noBattery;
}

// ------------------------------------------------- GitHub JSON, both ways ---

// Finds a string value by a path of keys, e.g. {"object", "sha"}.
inline bool jsonString(const std::string &text, std::initializer_list<const char *> path,
                       std::string &out) {
    json_lite::Parser p(text);
    for (auto key : path) {
        if (!p.eat('{')) return false;
        bool found = false;
        if (!p.eat('}')) {
            do {
                std::string k;
                if (!p.str(k) || !p.eat(':')) return false;
                if (k == key) {
                    found = true;
                    break;
                }
                if (!p.skip()) return false;
            } while (p.eat(','));
        }
        if (!found) return false;
    }
    return p.str(out);
}

struct TreeItem {
    std::string path, sha;
    uint32_t size = 0;
};

inline std::string treeBody(const std::string &baseTree, const std::vector<TreeItem> &items) {
    std::string out = "{\"base_tree\":";
    json_lite::quote(out, baseTree);
    out += ",\"tree\":[";
    for (size_t k = 0; k < items.size(); k++) {
        if (k) out += ',';
        out += "{\"path\":";
        json_lite::quote(out, items[k].path);
        out += ",\"mode\":\"100644\",\"type\":\"blob\",\"sha\":";
        json_lite::quote(out, items[k].sha);
        out += '}';
    }
    return out + "]}";
}

inline std::string commitBody(const std::string &message, const std::string &tree,
                              const std::string &parent) {
    std::string out = "{\"message\":";
    json_lite::quote(out, message);
    out += ",\"tree\":";
    json_lite::quote(out, tree);
    out += ",\"parents\":[";
    json_lite::quote(out, parent);
    return out + "]}";
}

inline std::string refBody(const std::string &commit) {
    std::string out = "{\"sha\":";
    json_lite::quote(out, commit);
    return out + ",\"force\":false}";
}

// Reads a GitHub tree listing ({"sha":..., "tree": [{"path":..., "type":
// "blob", "sha":..., "size": N, ...}, ...], "truncated": false}) one
// character at a time, so a long listing never has to fit in memory. Calls
// onItem for each blob.
struct TreeScanner {
    std::function<void(const TreeItem &)> onItem;
    int depth      = 0;      // {} and [] nesting
    bool inStr     = false;
    bool esc       = false;
    bool inTree    = false;  // inside the "tree" array
    int treeDepth  = 0;
    std::string obj;         // the item being read (depth treeDepth + 1)
    std::string lastStr;     // the last string at depth 1 (a key, maybe "tree")
    std::string cur;
    bool truncated = false;

    void finishItem() {
        json_lite::Parser p(obj);
        TreeItem it;
        std::string type;
        if (!p.eat('{')) return;
        if (!p.eat('}')) {
            do {
                std::string k;
                if (!p.str(k) || !p.eat(':')) return;
                p.ws();
                if (k == "path") {
                    if (!p.str(it.path)) return;
                } else if (k == "sha") {
                    if (!p.str(it.sha)) return;
                } else if (k == "type") {
                    if (!p.str(type)) return;
                } else if (k == "size") {
                    p.ws();
                    bool digit = p.i < p.s.size() && p.s[p.i] >= '0' && p.s[p.i] <= '9';
                    if (digit ? !parseU32(p, it.size) : !p.skip()) return;
                } else if (!p.skip()) {
                    return;
                }
            } while (p.eat(','));
        }
        if (type == "blob" && it.sha.size() == 40 && onItem) onItem(it);
    }

    void feed(char c) {
        bool inItem = inTree && depth > treeDepth;
        if (inItem) obj += c;
        if (inStr) {
            if (esc) esc = false;
            else if (c == '\\') esc = true;
            else if (c == '"') inStr = false;
            else if (depth == 1 && !inItem) cur += c;
            return;
        }
        switch (c) {
            case '"':
                inStr = true;
                cur.clear();
                break;
            case '{':
            case '[':
                depth++;
                if (c == '[' && depth == 2 && lastStr == "tree") {
                    inTree    = true;
                    treeDepth = depth;
                } else if (inTree && depth == treeDepth + 1) {
                    obj = "{";
                }
                break;
            case '}':
            case ']':
                if (inTree && depth == treeDepth + 1 && c == '}') finishItem();
                if (inTree && depth == treeDepth && c == ']') inTree = false;
                depth--;
                break;
            case ':':
                if (depth == 1) lastStr = cur;
                break;
            case 't':
                // "truncated": true at the top level
                if (depth == 1 && lastStr == "truncated") truncated = true;
                break;
            default: break;
        }
    }
};

}  // namespace file_sync_logic
