#include "launcher_link.h"

#include <Preferences.h>
#include <SD.h>
#include <esp_ota_ops.h>
#include <esp_partition.h>
#include <esp_sleep.h>
#include <esp_system.h>
#include <mbedtls/sha256.h>

#include "config.h"
#include "storage.h"

namespace launcher_link {

namespace {

// Shared with launcher/sakura/sakura_handoff.cpp (see launcher/README.md).
constexpr const char *kNs         = "sakura";
constexpr const char *kDir        = "/sakura";
constexpr const char *kUpdateBin  = "/sakura/update.bin";
constexpr const char *kUpdateTxt  = "/sakura/update.txt";
constexpr const char *kCurrentBin = "/sakura/current.bin";
constexpr const char *kCurrentTxt = "/sakura/current.txt";
constexpr const char *kGoodBin    = "/sakura/good.bin";
constexpr const char *kGoodTxt    = "/sakura/good.txt";

int s_present         = -1;  // -1 = not checked yet
bool s_unconfirmed    = false;
bool s_rolledBack     = false;
uint32_t s_bad        = 0;

File s_file;
mbedtls_sha256_context s_sha;
size_t s_size    = 0;
size_t s_written = 0;

uint32_t readBuild(const char *txt) {
    File f = SD.open(txt, FILE_READ);
    if (!f) return 0;
    uint32_t build = 0;
    while (f.available()) {
        String line = f.readStringUntil('\n');
        line.trim();
        if (line.startsWith("build=")) build = strtoul(line.c_str() + 6, nullptr, 10);
    }
    f.close();
    return build;
}

bool replaceFile(const char *from, const char *to) {
    if (!SD.exists(from)) return false;
    if (SD.exists(to) && !SD.remove(to)) return false;
    return SD.rename(from, to);
}

}  // namespace

bool present() {
    if (s_present < 0) {
        const esp_partition_t *launcher =
            esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_TEST, nullptr);
        const esp_partition_t *running = esp_ota_get_running_partition();
        s_present = launcher && running && launcher->address != running->address;
    }
    return s_present == 1;
}

void begin() {
    if (!present()) return;
    const esp_partition_t *running = esp_ota_get_running_partition();

    Preferences p;
    p.begin(kNs, false);
    if (p.getString("label", "") != running->label) p.putString("label", running->label);
    uint32_t inst = p.getUInt("inst", 0);
    uint32_t ok   = p.getUInt("ok", 0);
    if (inst != (uint32_t)FW_VERSION) {
        // Installed some other way (the Launcher's own menu, or USB): the
        // person chose this build, so the launcher must not roll it back.
        inst = ok = (uint32_t)FW_VERSION;
        p.putUInt("inst", inst);
        p.putUInt("ok", ok);
        p.putUChar("tries", 0);
        p.putUChar("fail", 0);
    }
    s_bad         = p.getUInt("bad", 0);
    s_rolledBack  = p.getUChar("rb", 0) != 0;
    if (s_rolledBack) p.remove("rb");
    p.end();

    s_unconfirmed = inst == (uint32_t)FW_VERSION && ok != (uint32_t)FW_VERSION;
    if (s_bad != 0 && (uint32_t)FW_VERSION > s_bad) s_bad = 0;  // a newer build is fine to offer

    // An unconfirmed build that crashed restarts straight into itself (only a
    // power-on or a wake-up goes to the launcher), so send it back from here.
    esp_reset_reason_t r = esp_reset_reason();
    if (s_unconfirmed && (r == ESP_RST_PANIC || r == ESP_RST_INT_WDT || r == ESP_RST_TASK_WDT || r == ESP_RST_WDT)) {
        Serial.printf("[launcher] unconfirmed build crashed (reset reason %d), returning\n", (int)r);
        returnToLauncher(true);
    }
}

bool isUnconfirmed() { return s_unconfirmed; }
uint32_t badVersion() { return s_bad; }
bool rolledBackThisBoot() { return s_rolledBack; }

void confirm() {
    if (!present()) return;
    Preferences p;
    p.begin(kNs, false);
    p.putUInt("ok", (uint32_t)FW_VERSION);
    p.putUChar("tries", 0);
    p.putUChar("fail", 0);
    p.end();
    s_unconfirmed = false;

    // The image the launcher just installed becomes the one it restores if a
    // later update fails. The build is confirmed either way: it does run, and
    // not confirming it would make the launcher roll back a healthy build.
    // The old good.bin is only replaced once both new files are there, and its
    // .txt goes first, so a half-done move never pairs new data with old
    // metadata (the launcher's checksum check would then refuse it anyway).
    if (storage::mount() && SD.exists(kCurrentBin) && readBuild(kCurrentTxt) == (uint32_t)FW_VERSION) {
        bool saved = (!SD.exists(kGoodTxt) || SD.remove(kGoodTxt)) && replaceFile(kCurrentBin, kGoodBin) &&
                     replaceFile(kCurrentTxt, kGoodTxt);
        if (!saved) Serial.println("[launcher] could not save good.bin: no rollback copy of this build");
    }
}

String handoffBlocker() {
    // The launcher's bootloader starts the launcher on a power-on and on a
    // wake-up from deep sleep, unless one of these Launcher settings is on.
    Preferences p;
    if (!p.begin("launcher", true)) return "";
    bool ddlb  = p.getUChar("DDLB", 0) != 0;
    int32_t key = p.getInt("LauncherOnKey", -1);
    p.end();
    if (key > 0) return "Launcher only starts with its boot key";
    if (ddlb) return "Launcher ignores wake-ups (DeepSleep setting)";
    return "";
}

void returnToLauncher(bool failed) {
    if (failed) {
        Preferences p;
        p.begin(kNs, false);
        p.putUChar("fail", 1);
        p.end();
    }
    Serial.println("[launcher] returning to the launcher");
    Serial.flush();
    // A short deep sleep: the wake-up counts as a reset the launcher's
    // bootloader sends to the launcher (esp_restart() would come back here).
    esp_sleep_enable_timer_wakeup(200 * 1000);
    esp_deep_sleep_start();
}

bool stageBegin(size_t size) {
    stageAbort();
    if (!storage::mount()) return false;
    if (!SD.exists(kDir) && !SD.mkdir(kDir)) return false;
    if (SD.exists(kUpdateTxt)) SD.remove(kUpdateTxt);  // never pair new data with an old .txt
    if (size > 0 && SD.totalBytes() - SD.usedBytes() < (uint64_t)size + 64 * 1024) return false;
    s_file = SD.open(kUpdateBin, FILE_WRITE);
    if (!s_file) return false;
    mbedtls_sha256_init(&s_sha);
    mbedtls_sha256_starts(&s_sha, 0);
    s_size    = size;
    s_written = 0;
    return true;
}

bool stageWrite(const uint8_t *data, size_t len) {
    if (!s_file) return false;
    if (s_written == 0 && len > 0 && data[0] != 0xE9) return false;  // not an app image
    if (s_file.write(data, len) != len) return false;
    mbedtls_sha256_update(&s_sha, data, len);
    s_written += len;
    return true;
}

bool stageFinish(uint32_t build, const String &name) {
    if (!s_file) return false;
    s_file.close();
    uint8_t digest[32];
    mbedtls_sha256_finish(&s_sha, digest);
    mbedtls_sha256_free(&s_sha);
    if (s_written == 0 || (s_size > 0 && s_written != s_size)) {
        SD.remove(kUpdateBin);
        return false;
    }
    char hex[65];
    for (int i = 0; i < 32; i++) sprintf(hex + i * 2, "%02x", digest[i]);

    File t = SD.open(kUpdateTxt, FILE_WRITE);
    if (!t) return false;
    t.printf("build=%lu\nname=%s\nsize=%u\nsha256=%s\n", (unsigned long)build, name.c_str(),
             (unsigned)s_written, hex);
    t.close();

    Preferences p;
    p.begin(kNs, false);
    p.putUInt("pend", build);
    p.end();
    return true;
}

void stageAbort() {
    if (!s_file) return;
    s_file.close();
    mbedtls_sha256_free(&s_sha);
    SD.remove(kUpdateBin);
}

}  // namespace launcher_link
