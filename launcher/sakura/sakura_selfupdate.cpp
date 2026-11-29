// See sakura_selfupdate.h.
#include "sakura_selfupdate.h"

#include <Arduino.h>
#include <esp_app_format.h>
#include <esp_flash.h>
#include <esp_image_format.h>
#include <esp_ota_ops.h>
#include <esp_partition.h>
#include <esp_sleep.h>
#include <mbedtls/sha256.h>
#include <nvs.h>

#include "display.h"
#include "globals.h"
#include "idf/idf_http_client.h"
#include "idf/idf_update.h"
#include "onlineLauncher.h"
#include "partition_table_model.h"
#include "partitioner.h"
#include "utils.h"

// Injected by support_files/sakura_version.py (launcher/sakura_version.py).
#ifndef SAKURA_LAUNCHER_VERSION
#define SAKURA_LAUNCHER_VERSION 0
#endif
#ifndef SAKURA_LAUNCHER_VERSION_NAME
#define SAKURA_LAUNCHER_VERSION_NAME "0.0.0"
#endif
#ifndef SAKURA_REPO
#define SAKURA_REPO ""
#endif

namespace {

constexpr const char *kNs        = "sakura_l";
constexpr const char *kTempLabel = "launcher_new";
// How long a new launcher must run from its temporary slot before it
// replaces the old one.
constexpr uint32_t kHealthyMs = 15000;
constexpr size_t kSector      = 0x1000;

struct LState {
    uint32_t pend     = 0;  // launcher build being installed, 0 = none
    uint32_t tmp      = 0;  // flash address of the temporary slot, 0 = none
    uint32_t lastfail = 0;  // build whose update failed last
    String prev;            // app selected to boot before the update
};

LState load() {
    LState st;
    nvs_handle_t h;
    if (nvs_open(kNs, NVS_READONLY, &h) != ESP_OK) return st;
    nvs_get_u32(h, "pend", &st.pend);
    nvs_get_u32(h, "tmp", &st.tmp);
    nvs_get_u32(h, "lastfail", &st.lastfail);
    char label[17] = {0};
    size_t len     = sizeof(label);
    if (nvs_get_str(h, "prev", label, &len) == ESP_OK) st.prev = label;
    nvs_close(h);
    return st;
}

// Returns false if anything could not be stored. Steps that change flash or
// the boot selection only go ahead after a successful save, so a restart at
// any point finds a record of what to finish or clean up.
bool save(const LState &st) {
    nvs_handle_t h;
    if (nvs_open(kNs, NVS_READWRITE, &h) != ESP_OK) return false;
    bool ok = nvs_set_u32(h, "pend", st.pend) == ESP_OK && nvs_set_u32(h, "tmp", st.tmp) == ESP_OK &&
              nvs_set_u32(h, "lastfail", st.lastfail) == ESP_OK &&
              nvs_set_str(h, "prev", st.prev.c_str()) == ESP_OK && nvs_commit(h) == ESP_OK;
    nvs_close(h);
    return ok;
}

// Points the boot selection at the app that was selected before the update.
void restoreBoot(const LState &st) {
    if (!st.prev.length()) return;
    LauncherPartitionTable table;
    if (!launcherPartitionReadCurrent(table, nullptr)) return;
    const LauncherPartitionEntry *e = launcherPartitionFindByLabel(table, st.prev.c_str());
    if (e && e->isOtaApp()) launcherPartitionSetOtaBoot(table, e->subtype, nullptr);
}

// Removes the temporary slot from the partition table. Its address is only
// forgotten once that worked (nothing to remove also counts), so a failed
// cleanup is retried at the next boot.
bool removeTemp(LState &st) {
    if (!st.tmp) return true;
    if (!launcherUpdateRepairPartitionTable(st.tmp, nullptr)) return false;
    st.tmp = 0;
    return true;
}

// Restarts into the launcher slot: a wake-up from deep sleep is a reset the
// bootloader sends to the launcher (unless the "DeepSleep starts Launcher"
// setting is off; then the selected app starts, which is fine too).
[[noreturn]] void restartIntoLauncher() {
    esp_sleep_enable_timer_wakeup(200 * 1000);
    esp_deep_sleep_start();
}

// The new launcher, running from its temporary slot, after setup() has
// finished and while its menu and main loop run normally: if it has not
// crashed or hung after kHealthyMs, it copies itself into the launcher slot.
// No drawing here: the menu owns the screen. The launcher slot says
// "Launcher updated" after the restart.
void healthTask(void *) {
    vTaskDelay(pdMS_TO_TICKS(kHealthyMs));
    LState st = load();
    const esp_partition_t *running = esp_ota_get_running_partition();
    const esp_partition_t *slot =
        esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_TEST, nullptr);
    if (!running || !slot || running->size > slot->size) {
        vTaskDelete(nullptr);  // the old launcher cleans up at the next power-on
    }
    // From here the old launcher is gone. A power loss mid-copy is fine: the
    // bootloader then falls back to this temporary copy, which copies again.
    if (!launcherUpdateErasePartition(slot) || !launcherUpdateCopyPartition(running, slot, nullptr)) {
        esp_restart();  // back into this temporary copy, which tries again
    }
    removeTemp(st);  // if this fails, the launcher slot retries it
    save(st);
    restoreBoot(st);
    restartIntoLauncher();
}

void startHealthCheck() {
    bootToApp = false;  // stay in the launcher's menu while it is checked
    displayRedStripe("New launcher: checking it runs (" + String(kHealthyMs / 1000) + " s)");
    delay(1500);
    xTaskCreate(healthTask, "sakura_lhealth", 6144, nullptr, 1, nullptr);
}

bool confirm(const String &question) {
    bool yes = false;
    std::vector<Option> opts = {
        {"Install", [&]() { yes = true; }},
        {"Cancel", [&]() { yes = false; }},
    };
    displayRedStripe(question);
    loopOptions(opts);
    return yes;
}

struct Download {
    uint32_t address = 0;
    size_t size      = 0;
    size_t written   = 0;
    bool ok          = true;
    uint8_t first[kSector];
    size_t firstLen = 0;
    mbedtls_sha256_context sha;
};

bool onChunk(const uint8_t *data, size_t len, void *ctx) {
    Download &d = *static_cast<Download *>(ctx);
    if (d.written + len > d.size) return d.ok = false;
    mbedtls_sha256_update(&d.sha, data, len);
    // The first sector (image header) is held back and written last, so an
    // interrupted download never leaves a bootable half-image.
    while (len > 0 && d.written < kSector) {
        size_t n = min(len, kSector - d.written);
        memcpy(d.first + d.written, data, n);
        d.firstLen = d.written + n;
        d.written += n;
        data += n;
        len -= n;
    }
    if (len > 0) {
        if (esp_flash_write(nullptr, data, d.address + d.written, len) != ESP_OK) return d.ok = false;
        d.written += len;
    }
    progressHandler(d.written, d.size);
    return true;
}

String field(const String &body, const String &key) {
    int start = 0;
    while (start < (int)body.length()) {
        int end = body.indexOf('\n', start);
        if (end < 0) end = body.length();
        String line = body.substring(start, end);
        line.trim();
        if (line.startsWith(key + "=")) return line.substring(key.length() + 1);
        start = end + 1;
    }
    return "";
}

}  // namespace

void sakuraLauncherBoot() {
    LState st = load();
    const esp_partition_t *running = esp_ota_get_running_partition();
    if (!running) return;

    if (running->subtype != ESP_PARTITION_SUBTYPE_APP_TEST) {
        if (st.pend == (uint32_t)SAKURA_LAUNCHER_VERSION && st.tmp == running->address) {
            startHealthCheck();
            return;
        }
        partitionCrawler();  // installed some other way: upstream's own self-copy
        return;
    }

    // Running from the launcher slot.
    if (st.pend && st.pend == (uint32_t)SAKURA_LAUNCHER_VERSION) {
        // The temporary slot is normally gone already; a power loss right
        // after the copy can leave it, so remove it here too.
        removeTemp(st);
        st.pend = 0;
        save(st);
        restoreBoot(st);
        displayMsg("Launcher updated to " + String(SAKURA_LAUNCHER_VERSION_NAME), false);
        return;
    }
    if (st.pend) {
        // Still the old launcher: the new one crashed, hung or was switched
        // off before it replaced this one.
        st.lastfail = st.pend;
        st.pend     = 0;
        removeTemp(st);
        save(st);
        restoreBoot(st);
        displayError("Launcher update " + String(st.lastfail) + " failed", false);
        delay(3000);
        return;
    }
    if (st.tmp) {
        // Interrupted before the download finished, or a cleanup that failed.
        if (removeTemp(st)) save(st);
        restoreBoot(st);
    }
}

void sakuraLauncherUpdateMenu() {
    if (!strlen(SAKURA_REPO)) {
        displayError("Built without an update repo", true);
        return;
    }
    if (!ensureWifiConnected()) {
        displayError("No Wi-Fi", true);
        return;
    }
    displayRedStripe("Checking GitHub...");
    String base = String("https://github.com/") + SAKURA_REPO + "/releases/latest/download/";
    String body;
    LauncherHttpResponse resp;
    if (!launcherHttpGetToString((base + "version.txt").c_str(), body, 4096, &resp) || resp.status != 200) {
        displayError("Could not reach GitHub (" + String(resp.status) + ")", true);
        return;
    }
    uint32_t code = strtoul(field(body, "launcher").c_str(), nullptr, 10);
    String name   = field(body, "launcher_name");
    size_t size   = strtoul(field(body, "launcher_size").c_str(), nullptr, 10);
    String want   = field(body, "launcher_sha256");
    want.toLowerCase();
    if (!code || !size || want.length() != 64) {
        displayError("Release has no launcher", true);
        return;
    }
    if (!name.length()) name = String(code);
    if (code <= (uint32_t)SAKURA_LAUNCHER_VERSION) {
        displayMsg("Launcher is up to date (" + String(SAKURA_LAUNCHER_VERSION_NAME) + ")", true);
        return;
    }
    LState st = load();
    String q  = "Install launcher " + name + "?";
    if (st.lastfail == code) q = "Retry launcher " + name + " (failed before)?";
    if (!confirm(q)) return;

    const esp_partition_t *slot =
        esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_TEST, nullptr);
    if (!slot || size > slot->size) {
        displayError("Too big for the launcher slot: USB needed", true);
        return;
    }

    // Remember what to boot afterwards, before the partition table changes.
    const esp_partition_t *boot = esp_ota_get_boot_partition();
    st.prev = (boot && boot->subtype != ESP_PARTITION_SUBTYPE_APP_TEST) ? String(boot->label) : String("");

    // A temporary slot in free flash. Its address is saved before the table
    // is written, so an interrupted update can always be cleaned up at the
    // next boot (removing an entry that never got written is a no-op).
    LauncherPartitionTable table;
    LauncherPartitionEntry entry;
    String err;
    if (!launcherPartitionReadCurrent(table, &err) ||
        !launcherPartitionCreateOtaApp(table, size, kTempLabel, &entry, &err)) {
        displayError("No room for the update: " + err, true);
        return;
    }
    st.tmp  = entry.offset;
    st.pend = 0;
    if (!save(st)) {
        displayError("Could not save update state", true);
        return;
    }
    if (!launcherPartitionWriteGeneratedTable(table, &err)) {
        st.tmp = 0;
        save(st);
        displayError("Partition table: " + err, true);
        return;
    }

    static Download d;
    d          = Download();
    d.address  = entry.offset;
    d.size     = size;
    mbedtls_sha256_init(&d.sha);
    mbedtls_sha256_starts(&d.sha, 0);
    bool ok = esp_flash_erase_region(nullptr, entry.offset, (size + kSector - 1) / kSector * kSector) == ESP_OK;
    displayRedStripe("Downloading launcher " + name);
    ok = ok && launcherHttpGetStream((base + "launcher.bin").c_str(), onChunk, &d, &resp) && d.ok &&
         resp.status == 200 && d.written == size;
    uint8_t digest[32];
    mbedtls_sha256_finish(&d.sha, digest);
    mbedtls_sha256_free(&d.sha);
    char hex[65];
    for (int i = 0; i < 32; i++) sprintf(hex + i * 2, "%02x", digest[i]);
    if (ok && want != hex) ok = false;
    if (ok) ok = esp_flash_write(nullptr, d.first, entry.offset, d.firstLen) == ESP_OK;
    if (ok) {
        esp_partition_pos_t pos = {entry.offset, entry.size};
        esp_image_metadata_t md;
        ok = esp_image_verify(ESP_IMAGE_VERIFY, &pos, &md) == ESP_OK;
    }
    if (!ok) {
        removeTemp(st);
        save(st);
        displayError("Download or check failed", true);
        return;
    }

    // Without this record the new launcher would not know it is on trial.
    st.pend = code;
    if (!save(st) || !launcherPartitionSetOtaBoot(table, entry.subtype, &err)) {
        st.pend = 0;
        removeTemp(st);
        save(st);
        displayError("Could not start the update " + err, true);
        return;
    }
    displayRedStripe("Starting launcher " + name);
    releaseHeapObjectsAndReboot();  // a normal restart follows the boot selection
}
