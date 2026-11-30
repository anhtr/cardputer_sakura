#include "storage.h"

#include <SD.h>
#include <SPI.h>

namespace storage {

namespace {
// Cardputer / Cardputer ADV microSD wiring.
constexpr int kSck  = 40;
constexpr int kMiso = 39;
constexpr int kMosi = 14;
constexpr int kCs   = 12;
bool s_mounted      = false;
bool s_spiStarted   = false;
}  // namespace

bool mount() {
    if (s_mounted) return true;
    if (!s_spiStarted) {
        SPI.begin(kSck, kMiso, kMosi, kCs);
        s_spiStarted = true;
    }
    s_mounted = SD.begin(kCs, SPI, 25000000, kMount);
    if (s_mounted) SD.mkdir(kAppsRel);
    return s_mounted;
}

bool mounted() { return s_mounted; }

bool makeDirs(const char *sdPath) {
    String path(sdPath);
    for (int i = 1; i <= (int)path.length(); i++) {
        if (i == (int)path.length() || path[i] == '/') {
            String part = path.substring(0, i);
            if (!SD.exists(part) && !SD.mkdir(part)) return false;
        }
    }
    return true;
}

namespace {
bool readFile(const String &path, std::string &out) {
    File f = SD.open(path, FILE_READ);
    if (!f) return false;
    out.clear();
    char buf[128];
    while (f.available()) {
        int n = f.read((uint8_t *)buf, sizeof(buf));
        if (n <= 0) break;
        out.append(buf, n);
    }
    f.close();
    return true;
}
}  // namespace

bool readText(const char *sdPath, std::string &out) {
    if (!mount()) return false;
    return readFile(sdPath, out) || readFile(String(sdPath) + ".tmp", out);
}

bool writeText(const char *sdPath, const std::string &text) {
    if (!mount()) return false;
    String path(sdPath), tmp = path + ".tmp";
    int slash = path.lastIndexOf('/');
    if (slash > 0) makeDirs(path.substring(0, slash).c_str());
    File f = SD.open(tmp, FILE_WRITE);
    if (!f) return false;
    size_t written = f.write((const uint8_t *)text.data(), text.size());
    f.close();
    if (written != text.size()) {
        SD.remove(tmp);
        return false;
    }
    SD.remove(path);
    return SD.rename(tmp, path);
}

}  // namespace storage
