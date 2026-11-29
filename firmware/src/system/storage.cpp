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

}  // namespace storage
