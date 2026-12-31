#include "sakura_files.h"

#include <Preferences.h>
#include <SD.h>

#include "../system/storage.h"

namespace sakura_files {

namespace {

// The count in flash. This key held the battery log's boot count before, so
// the numbers carry on from there.
constexpr const char *kPrefs = "battery";
constexpr const char *kKey   = "boots";

SemaphoreHandle_t s_lock = nullptr;
uint32_t s_boot          = 0;
bool s_onCard            = false;  // the card has seen this boot's number

uint32_t readCount(const String &path) {
    File f = SD.open(path, FILE_READ);
    if (!f) return 0;
    String t = f.readStringUntil('\n');
    f.close();
    t.trim();
    return (uint32_t)strtoul(t.c_str(), nullptr, 10);
}

void saveFlash() {
    Preferences p;
    p.begin(kPrefs, false);
    p.putUInt(kKey, s_boot);
    p.end();
}

// Brings the card and this boot's number in line. Only before anything was
// named with the number, so raising it is harmless.
void syncCard() {
    if (s_onCard || !storage::mounted()) return;
    String part = String(kBootCount) + ".part";
    // A power loss between the remove and the rename below leaves only .part.
    uint32_t onCard = max(readCount(kBootCount), readCount(part));
    if (onCard >= s_boot) {
        s_boot = onCard + 1;
        saveFlash();
    }
    if (!SD.exists(kLogs)) storage::makeDirs(kLogs);
    File f = SD.open(part, FILE_WRITE);
    if (!f) return;
    f.printf("%u\n", (unsigned)s_boot);
    f.close();
    if (SD.exists(kBootCount)) SD.remove(kBootCount);
    if (SD.rename(part, kBootCount)) s_onCard = true;
}

}  // namespace

void countBoot() {
    if (s_lock) return;
    s_lock = xSemaphoreCreateMutex();
    Preferences p;
    p.begin(kPrefs, true);
    s_boot = p.getUInt(kKey, 0) + 1;
    p.end();
    saveFlash();
    syncCard();
}

uint32_t bootNumber() {
    if (!s_lock) return 0;
    xSemaphoreTake(s_lock, portMAX_DELAY);
    syncCard();
    uint32_t n = s_boot;
    xSemaphoreGive(s_lock);
    return n;
}

String appDir(const String &folder) { return String(kApps) + "/" + folder; }
String privateDir(const String &folder) { return String(kPrivateApps) + "/" + folder; }

String freshName(const String &base, const char *ext) {
    String name = base + ext;
    for (int i = 2; SD.exists(name); i++) name = base + "_" + i + ext;
    return name;
}

}  // namespace sakura_files
