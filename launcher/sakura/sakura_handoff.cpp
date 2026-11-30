// See sakura_handoff.h. The NVS keys and SD files are documented in
// launcher/README.md; the guest side is firmware/src/system/launcher_link.cpp.
#include "sakura_handoff.h"

#include <Arduino.h>
#include <SD.h>
#include <esp_app_format.h>
#include <esp_flash.h>
#include <esp_image_format.h>
#include <esp_partition.h>
#include <mbedtls/sha256.h>
#include <nvs.h>

#include "app_registry.h"
#include "display.h"
#include "globals.h"
#include "partition_table_model.h"

bool setupSdCard();  // sd_functions.cpp

namespace {

constexpr const char *kNs         = "sakura";
constexpr const char *kUpdateBin  = "/sakura/update.bin";
constexpr const char *kUpdateTxt  = "/sakura/update.txt";
constexpr const char *kCurrentBin = "/sakura/current.bin";
constexpr const char *kCurrentTxt = "/sakura/current.txt";
constexpr const char *kGoodBin    = "/sakura/good.bin";
constexpr const char *kGoodTxt    = "/sakura/good.txt";

// Power-ons a new build gets to confirm itself before it counts as failed.
// A crash or a hang is reported by the guest right away; this only covers
// the device being switched off during the first 20 seconds.
constexpr uint8_t kMaxTries = 3;

// When an update no longer fits Sakura's slot, the slot is rebuilt this much
// bigger than the image, so it does not have to grow again on every update.
constexpr uint32_t kGrowRoom = 512 * 1024;

constexpr size_t kSector = 0x1000;
uint8_t s_buf[kSector];

// Where an image goes in flash. Not an esp_partition_t: after a resize the
// partition list loaded at boot is out of date.
struct Slot {
    uint32_t address = 0;
    uint32_t size    = 0;
};

struct State {
    String label;       // guest's app partition, written by the guest
    uint32_t inst  = 0; // build the Launcher last installed
    uint32_t ok    = 0; // build the guest confirmed as healthy
    uint32_t bad   = 0; // build that failed; the guest won't re-stage it
    uint32_t pend  = 0; // build waiting in update.bin, 0 = none
    uint8_t tries  = 0; // power-ons of `inst` while unconfirmed
    uint8_t fail   = 0; // guest reported a crash or hang
};

struct Meta {
    uint32_t build = 0;
    String name;
    size_t size = 0;
    String sha;  // lowercase hex SHA-256 of the .bin file
};

bool readState(State &s) {
    nvs_handle_t h;
    if (nvs_open(kNs, NVS_READONLY, &h) != ESP_OK) return false;  // guest never ran
    char label[17] = {0};
    size_t len     = sizeof(label);
    if (nvs_get_str(h, "label", label, &len) == ESP_OK) s.label = label;
    nvs_get_u32(h, "inst", &s.inst);
    nvs_get_u32(h, "ok", &s.ok);
    nvs_get_u32(h, "bad", &s.bad);
    nvs_get_u32(h, "pend", &s.pend);
    nvs_get_u8(h, "tries", &s.tries);
    nvs_get_u8(h, "fail", &s.fail);
    nvs_close(h);
    return true;
}

void saveState(const State &s, bool rolledBack = false) {
    nvs_handle_t h;
    if (nvs_open(kNs, NVS_READWRITE, &h) != ESP_OK) return;
    nvs_set_u32(h, "inst", s.inst);
    nvs_set_u32(h, "ok", s.ok);
    nvs_set_u32(h, "bad", s.bad);
    nvs_set_u32(h, "pend", s.pend);
    nvs_set_u8(h, "tries", s.tries);
    nvs_set_u8(h, "fail", s.fail);
    if (rolledBack) nvs_set_u8(h, "rb", 1);  // guest shows "went back" once
    nvs_commit(h);
    nvs_close(h);
}

bool readMeta(const char *path, Meta &m) {
    File f = SDM.open(path, FILE_READ);
    if (!f) return false;
    while (f.available()) {
        String line = f.readStringUntil('\n');
        line.trim();
        int eq = line.indexOf('=');
        if (eq <= 0) continue;
        String k = line.substring(0, eq), v = line.substring(eq + 1);
        if (k == "build") m.build = strtoul(v.c_str(), nullptr, 10);
        if (k == "name") m.name = v;
        if (k == "size") m.size = strtoul(v.c_str(), nullptr, 10);
        if (k == "sha256") {
            v.toLowerCase();
            m.sha = v;
        }
    }
    f.close();
    if (!m.name.length()) m.name = String(m.build);
    return m.build != 0 && m.size != 0 && m.sha.length() == 64;
}

// Checks a .bin on the SD card before anything is erased: size, that it is an
// ESP32-S3 app image (not a merged bin), and the SHA-256 the guest recorded.
bool checkFile(const char *bin, const Meta &m, String &why) {
    File f = SDM.open(bin, FILE_READ);
    if (!f) {
        why = "file missing";
        return false;
    }
    if ((size_t)f.size() != m.size) {
        why = "size mismatch";
        f.close();
        return false;
    }
    esp_image_header_t hdr;
    if (f.read((uint8_t *)&hdr, sizeof(hdr)) != sizeof(hdr) || hdr.magic != ESP_IMAGE_HEADER_MAGIC ||
        hdr.chip_id != ESP_CHIP_ID_ESP32S3) {
        why = "not an ESP32-S3 app image";
        f.close();
        return false;
    }
    f.seek(0);
    mbedtls_sha256_context ctx;
    mbedtls_sha256_init(&ctx);
    mbedtls_sha256_starts(&ctx, 0);
    size_t total = 0;
    while (total < m.size) {
        int n = f.read(s_buf, sizeof(s_buf));
        if (n <= 0) break;
        mbedtls_sha256_update(&ctx, s_buf, n);
        total += n;
    }
    uint8_t digest[32];
    mbedtls_sha256_finish(&ctx, digest);
    mbedtls_sha256_free(&ctx);
    f.close();
    char hex[65];
    for (int i = 0; i < 32; i++) sprintf(hex + i * 2, "%02x", digest[i]);
    if (total != m.size || m.sha != hex) {
        why = "checksum mismatch";
        return false;
    }
    return true;
}

// Writes the image at `slot`. The first sector (with the image header) is
// written last, so an interrupted write leaves a slot the bootloader refuses
// to start, never a half-written image it would run.
bool flash(const char *bin, size_t size, const Slot &slot) {
    File f = SDM.open(bin, FILE_READ);
    if (!f) return false;
    size_t eraseLen = (size + kSector - 1) / kSector * kSector;
    if (size > slot.size || esp_flash_erase_region(nullptr, slot.address, eraseLen) != ESP_OK) {
        f.close();
        return false;
    }
    static uint8_t first[kSector];
    size_t firstLen = f.read(first, sizeof(first));
    size_t written  = firstLen;
    bool ok         = firstLen > 0;
    while (ok && written < size) {
        int n = f.read(s_buf, sizeof(s_buf));
        if (n <= 0) {
            ok = false;
            break;
        }
        ok = esp_flash_write(nullptr, s_buf, slot.address + written, n) == ESP_OK;
        written += n;
        progressHandler(written, size);
    }
    f.close();
    if (ok) ok = esp_flash_write(nullptr, first, slot.address, firstLen) == ESP_OK;
    if (!ok) return false;

    // Reads the image back from flash and checks its own SHA-256 and checksum.
    esp_partition_pos_t pos = {slot.address, slot.size};
    esp_image_metadata_t md;
    return esp_image_verify(ESP_IMAGE_VERIFY, &pos, &md) == ESP_OK;
}

uint32_t alignApp(uint32_t v) {
    return (v + LAUNCHER_APP_PARTITION_ALIGNMENT - 1) / LAUNCHER_APP_PARTITION_ALIGNMENT *
           LAUNCHER_APP_PARTITION_ALIGNMENT;
}

// Picks where an image of `size` bytes goes. If it fits Sakura's slot, there.
// Otherwise a bigger slot (image + kGrowRoom, or just the image if flash is
// tight), described in `newTable` for install() to write after the image.
// Free space away from the current slot is preferred: then the running build
// stays intact until the new table is written. Failing that, the slot's own
// space plus what follows it is reused; an interrupted install is then simply
// retried at the next power-on, as for any update.
bool planSlot(const State &s, const Slot &cur, size_t size, Slot &target, LauncherPartitionTable &newTable,
              bool &resize, String &why) {
    resize = false;
    if (size <= cur.size) {
        target = cur;
        return true;
    }
    LauncherPartitionTable table;
    String err;
    if (!launcherPartitionReadCurrent(table, &err)) {
        why = "partition table: " + err;
        return false;
    }
    const LauncherPartitionEntry *found = launcherPartitionFindByLabel(table, s.label.c_str());
    if (!found) {
        why = "Sakura slot not in table";
        return false;
    }
    LauncherPartitionEntry entry = *found;
    LauncherPartitionTable without = table;
    launcherPartitionRemoveEntryByOffset(without, entry.offset);

    LauncherPartitionRange r;
    uint32_t want = 0;
    for (uint32_t room : {kGrowRoom, (uint32_t)0}) {
        want = alignApp(size + room);
        if (launcherPartitionFindFreeRange(table, want, LAUNCHER_APP_PARTITION_ALIGNMENT, r, &err) ||
            launcherPartitionFindFreeRange(without, want, LAUNCHER_APP_PARTITION_ALIGNMENT, r, &err)) {
            entry.offset = r.offset;
            entry.size   = want;
            newTable     = without;
            if (!launcherPartitionAdd(newTable, entry, &err)) {
                why = "partition table: " + err;
                return false;
            }
            target = {entry.offset, entry.size};
            resize = true;
            return true;
        }
    }
    why = "no free flash for " + String(size / 1024) + " KB";
    return false;
}

// Installs a checked image into Sakura's slot, growing the slot first if the
// image no longer fits. The partition table is only rewritten after the image
// is written and verified.
bool install(const char *bin, const Meta &m, const State &s, const Slot &cur, String &why) {
    Slot target;
    LauncherPartitionTable newTable;
    bool resize = false;
    if (!planSlot(s, cur, m.size, target, newTable, resize, why)) return false;
    if (resize) displayRedStripe("Growing Sakura slot to " + String(target.size / 1024) + " KB");
    if (!flash(bin, m.size, target)) {
        why = "write or verify failed";
        return false;
    }
    if (resize) {
        String err;
        // The one step a power loss must not hit: the ESP32 keeps a single
        // copy of this table. It takes a fraction of a second.
        if (!launcherPartitionWriteGeneratedTable(newTable, &err)) {
            why = "partition table: " + err;
            return false;
        }
    }
    return true;
}

bool replaceFile(const char *from, const char *to) {
    if (!SDM.exists(from)) return false;
    if (SDM.exists(to) && !SDM.remove(to)) return false;
    return SDM.rename(from, to);
}

void boot(const State &s) {
    launcherBootAppByLabel(s.label.c_str());  // reboots on success
}

// The installed build failed (or could not be written). Put back good.bin if
// it is a different build, otherwise stop auto-booting for this power-on.
void restoreGood(State &s, const Slot &cur, const String &reason) {
    if (SDM.exists(kCurrentBin)) SDM.remove(kCurrentBin);
    if (SDM.exists(kCurrentTxt)) SDM.remove(kCurrentTxt);
    Meta g;
    String why;
    if (readMeta(kGoodTxt, g) && g.build != s.bad && checkFile(kGoodBin, g, why)) {
        displayRedStripe(reason + ", restoring " + g.name);
        if (install(kGoodBin, g, s, cur, why)) {
            s.inst  = g.build;
            s.ok    = g.build;  // it was confirmed when it became good.bin
            s.tries = 0;
            s.fail  = 0;
            saveState(s, true);
            boot(s);
            return;
        }
    }
    saveState(s);
    displayError(reason + ". Reinstall Sakura from SD", false);
    delay(3000);
    bootToApp = false;  // show the menu instead of booting a broken slot
}

}  // namespace

void sakuraBootHook() {
    State s;
    if (!readState(s) || !s.label.length()) return;
    const esp_partition_t *part =
        esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_ANY, s.label.c_str());
    if (!part || part->subtype < ESP_PARTITION_SUBTYPE_APP_OTA_MIN ||
        part->subtype >= ESP_PARTITION_SUBTYPE_APP_OTA_MAX) {
        return;  // Sakura was removed or moved; the Launcher's own menu handles it
    }
    const Slot cur = {part->address, part->size};
    bool unconfirmed = s.inst != 0 && s.inst != s.ok;
    if (!s.pend && !unconfirmed) return;  // the usual case: nothing to do
    bool failed = unconfirmed && (s.fail || s.tries >= kMaxTries);
    if (!setupSdCard()) {
        if (failed) {
            // good.bin is on the card. Booting the failed build again would
            // only loop, so show the menu and let the card be put back.
            displayError("Sakura failed. Insert SD card, restart", false);
            delay(3000);
            bootToApp = false;
        } else if (s.pend) {
            displayError("Sakura update needs the SD card", false);
            delay(2000);
        }
        return;
    }

    if (s.pend) {
        Meta m;
        String why;
        bool valid = false;
        if (!readMeta(kUpdateTxt, m)) why = "no update.txt";
        else if (m.build != s.pend) why = "wrong build";
        else valid = checkFile(kUpdateBin, m, why);
        s.pend = 0;
        if (!valid) {
            // Nothing was erased: the installed build keeps running.
            saveState(s);
            displayError("Sakura update skipped: " + why, false);
            delay(3000);
            return;
        }
        displayRedStripe("Installing Sakura " + m.name);
        if (install(kUpdateBin, m, s, cur, why)) {
            // The new build is in flash now, so it gets booted either way. If
            // the SD moves fail it just can't become good.bin; the previous
            // good.bin is untouched and still restorable.
            if (SDM.exists(kCurrentTxt)) SDM.remove(kCurrentTxt);
            if (!replaceFile(kUpdateBin, kCurrentBin) || !replaceFile(kUpdateTxt, kCurrentTxt)) {
                displayError("SD: no rollback copy of " + m.name, false);
                delay(2000);
            }
            s.inst  = m.build;
            s.tries = 1;
            s.fail  = 0;
            saveState(s);
            boot(s);
            return;
        }
        s.bad = m.build;
        Serial.printf("[sakura] install of %s failed: %s\n", m.name.c_str(), why.c_str());
        restoreGood(s, cur, "Install failed");
        return;
    }

    // An installed build that has not confirmed itself yet.
    if (!failed) {
        s.tries++;
        saveState(s);
        return;  // let it try again
    }
    s.bad = s.inst;
    restoreGood(s, cur, "Sakura " + String(s.inst) + " failed");
}
