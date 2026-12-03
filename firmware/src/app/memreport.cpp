#include "memreport.h"

#include <M5Cardputer.h>
#include <SD.h>
#include <esp_heap_caps.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <time.h>

#include "../runtime/api.h"
#include "../runtime/lua_host.h"
#include "../runtime/memory_policy.h"
#include "../system/boot_guard.h"
#include "../system/config.h"
#include "../system/github.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/wifi_setup.h"
#include "device_log.h"
#include "net_policy.h"
#include "sakura_files.h"

namespace memreport {

Quick quick() {
    Quick q;
    q.free    = heap_caps_get_free_size(MALLOC_CAP_INTERNAL);
    q.minBoot = heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL);
    q.largest = heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL);
    return q;
}

namespace {

using memory_policy::Network;

constexpr const char *kTestApp = "memtest";
constexpr int kBuckets         = 16;
constexpr uint32_t kWifiMs     = 15000;  // how long to wait for Wi-Fi to connect

// One snapshot of the internal heap.
struct Snap {
    uint32_t ms, free, alloc, largest, minInStep, usedBlocks, freeBlocks;
    uint32_t usedN[kBuckets], usedB[kBuckets], freeN[kBuckets], freeB[kBuckets];
};

Snap s_snap;  // static: the heap walker fills it while the heap is locked
File s_file;
bool s_cancel = false;

// Bucket 0: blocks under 16 bytes; bucket k: 8<<k up to 16<<k bytes; the
// last bucket also takes everything bigger (256 KB and up).
int bucketOf(size_t size) {
    int k = 0;
    for (size_t s = size >> 4; s && k < kBuckets - 1; s >>= 1) k++;
    return k;
}
uint32_t bucketMin(int k) { return k ? 8u << k : 0; }

// Runs with the heap locked: must not allocate, print or block.
bool walk(walker_heap_into_t, walker_block_info_t b, void *) {
    int k = bucketOf(b.size);
    if (b.used) {
        s_snap.usedN[k]++;
        s_snap.usedB[k] += b.size;
    } else {
        s_snap.freeN[k]++;
        s_snap.freeB[k] += b.size;
    }
    return true;
}

// The lowest free heap is tracked from here until endStep().
void beginStep() {
    heap_caps_monitor_local_minimum_free_size_stop();  // fails harmlessly if not on
    heap_caps_monitor_local_minimum_free_size_start();
}

const Snap &snapshot() {
    memset(&s_snap, 0, sizeof(s_snap));
    s_snap.ms = millis();
    multi_heap_info_t info;
    heap_caps_get_info(&info, MALLOC_CAP_INTERNAL);
    s_snap.free       = info.total_free_bytes;
    s_snap.alloc      = info.total_allocated_bytes;
    s_snap.largest    = info.largest_free_block;
    s_snap.minInStep  = info.minimum_free_bytes;  // since beginStep() while monitoring
    s_snap.usedBlocks = info.allocated_blocks;
    s_snap.freeBlocks = info.free_blocks;
    heap_caps_walk(MALLOC_CAP_INTERNAL, walk, nullptr);
    return s_snap;
}

void writeLine(const String &line) {
    if (s_file) s_file.print(line);
}

// Ends the step: takes the snapshot, then writes it (writing uses memory,
// so it comes after). `note` is free text without commas.
Snap endStep(const char *step, const String &note = "") {
    Snap s = snapshot();
    heap_caps_monitor_local_minimum_free_size_stop();
    char line[160];
    snprintf(line, sizeof(line), "step,%s,%u,%u,%u,%u,%u,%u,%u,", step, (unsigned)s.ms,
             (unsigned)s.free, (unsigned)s.alloc, (unsigned)s.largest, (unsigned)s.minInStep,
             (unsigned)s.usedBlocks, (unsigned)s.freeBlocks);
    String out = line;
    out += note;
    out += "\n";
    for (int k = 0; k < kBuckets; k++) {
        if (!s.usedN[k] && !s.freeN[k]) continue;
        snprintf(line, sizeof(line), "hist,%s,%u,%u,%u,%u,%u\n", step, (unsigned)bucketMin(k),
                 (unsigned)s.usedN[k], (unsigned)s.usedB[k], (unsigned)s.freeN[k],
                 (unsigned)s.freeB[k]);
        out += line;
    }
    writeLine(out);
    if (s_file) s_file.flush();
    return s;
}

// Each task's smallest free stack so far (ESP-IDF counts it in bytes).
void writeTasks(const char *step) {
    UBaseType_t n   = uxTaskGetNumberOfTasks() + 4;
    TaskStatus_t *t = (TaskStatus_t *)malloc(n * sizeof(TaskStatus_t));
    if (!t) return;
    n = uxTaskGetSystemState(t, n, nullptr);
    String out;
    char line[96];
    for (UBaseType_t i = 0; i < n; i++) {
        snprintf(line, sizeof(line), "task,%s,%s,%u\n", step, t[i].pcTaskName,
                 (unsigned)t[i].usStackHighWaterMark);
        out += line;
    }
    free(t);
    writeLine(out);
}

bool cancelled() {
    boot_guard::tick();
    if (ui::pollKey() && ui::isEscape(M5Cardputer.Keyboard.keysState())) s_cancel = true;
    return s_cancel;
}

// Waits, keeping the system going. False if the user stopped the report.
bool settle(uint32_t ms) {
    uint32_t start = millis();
    while (millis() - start < ms) {
        wifi_setup::tick();
        if (cancelled()) return false;
        delay(20);
    }
    return true;
}

void status(int row, const String &text, uint16_t color = TFT_WHITE) {
    ui::line(row, text, color);
}

String kb(int32_t bytes) {
    return String(bytes / 1024) + "K";
}

// One GET through the same code as net.get. Returns a note for the file.
// `peak` is how far free memory fell during the GET, below what was free
// just before it (so what an earlier step left allocated is not counted).
void httpStep(const char *step, const char *asset, size_t max, int32_t &peak) {
    uint32_t before = heap_caps_get_free_size(MALLOC_CAP_INTERNAL);
    beginStep();
    String note;
    {
        String body;
        bool overflow = false;
        int code      = api::httpGet(github::assetUrl(asset), max, body, overflow);
        boot_guard::tick();
        note = String("status=") + code + " bytes=" + body.length() +
               (overflow ? " capped" : "");
    }
    Snap out = endStep(step, note);
    peak     = (int32_t)before - (int32_t)out.minInStep;
}

// Runs apps/memtest at one network level and copies the rows it wrote into
// the report. Returns the lowest free heap while it ran (0 if it did not run).
uint32_t appStep(Network level, const char *name, const char *step, bool haveWifi,
                 uint32_t &limitOut) {
    if (level == Network::None) {
        wifi_setup::off();
    } else if (haveWifi && !wifi_setup::isConnected()) {
        wifi_setup::on(kWifiMs, cancelled);
    }
    if (!settle(1000)) return 0;

    String before = String("before_") + step;
    beginStep();
    Snap b         = endStep(before.c_str());
    uint32_t limit = memory_policy::appLimit(b.free, level);
    limitOut       = limit;

    // memtest appends its rows to this file in its data folder.
    char file[32];
    snprintf(file, sizeof(file), "/memtest_%05u.csv", (unsigned)sakura_files::bootNumber());
    String path = sakura_files::appDir(kTestApp) + file;
    size_t from = 0;
    if (File f = SD.open(path, FILE_READ)) {
        from = f.size();
        f.close();
    }

    device_log::setActivity("app:memtest");
    beginStep();
    lua_host::run(kTestApp, level);
    Snap s = endStep(step, String("level=") + name + " limit=" + limit +
                               " reserve=" + memory_policy::reserve(level) +
                               " wifi=" + (wifi_setup::isConnected() ? 1 : 0));
    ui::begin();  // apps may change fonts and colors
    device_log::setActivity("memreport");

    if (File f = SD.open(path, FILE_READ)) {
        f.seek(from);
        String out;
        while (f.available()) {
            String line = f.readStringUntil('\n');
            line.trim();
            if (line.length()) out += String("lua,") + step + "," + line + "\n";
        }
        f.close();
        writeLine(out);
    }
    return s.minInStep;
}

}  // namespace

void run() {
    s_cancel = false;
    device_log::setActivity("memreport");
    ui::screen("Memory report");
    ui::footer("Fn+Esc stop");
    if (!storage::mounted()) {
        status(0, "No SD card.", TFT_YELLOW);
        ui::footer("Any key to continue");
        ui::waitForKey(10000);
        return;
    }
    bool haveApp = SD.exists(String(storage::kAppsRel) + "/" + kTestApp);

    // The file: one per run, never a name that exists (ADR 0014).
    if (!SD.exists(sakura_files::kMemoryLogs)) storage::makeDirs(sakura_files::kMemoryLogs);
    char base[80];
    snprintf(base, sizeof(base), "%s/memreport_%05u", sakura_files::kMemoryLogs,
             (unsigned)sakura_files::bootNumber());
    String path = sakura_files::freshName(base, ".csv");
    s_file      = SD.open(path, FILE_WRITE);
    if (!s_file) {
        status(0, "Cannot write the SD card.", TFT_YELLOW);
        ui::footer("Any key to continue");
        ui::waitForKey(10000);
        return;
    }
    char utc[24] = "";
    time_t now   = time(nullptr);
    if (now > 1700000000) {
        struct tm tm;
        gmtime_r(&now, &tm);
        strftime(utc, sizeof(utc), "%Y-%m-%dT%H:%M:%SZ", &tm);
    }
    writeLine(String("run,fw_version,boot,utc\nrun,") + FW_VERSION_NAME + "," +
              sakura_files::bootNumber() + "," + utc + "\n" +
              "step,name,millis,free,allocated,largest,min_in_step,used_blocks,free_blocks,note\n"
              "hist,step,bucket_min_bytes,used_blocks,used_bytes,free_blocks,free_bytes\n"
              "task,step,name,stack_free_min_bytes\n"
              "lua,step,(rows from apps/memtest; see its main.lua)\n");

    // 1. Baseline: home screen idle, Wi-Fi off.
    status(0, "1/6 Baseline, Wi-Fi off...");
    wifi_setup::off();
    bool go = settle(1500);
    beginStep();
    go       = go && settle(1000);
    Snap s0  = endStep("baseline");
    writeTasks("baseline");

    // 2. Wi-Fi connected.
    bool haveWifi = false;
    Snap s1       = s0;
    if (go) {
        status(1, "2/6 Connecting to Wi-Fi...");
        beginStep();
        haveWifi = wifi_setup::hasSaved() && wifi_setup::on(kWifiMs, cancelled);
        go       = !s_cancel && settle(2000);
        s1       = endStep("wifi_on", haveWifi ? "" : "not connected");
        if (!haveWifi) status(1, "2/6 Wi-Fi did not connect", TFT_YELLOW);
    }

    // 3. HTTPS: a small GET, then one capped at 32 KB (the net.get default).
    int32_t httpsSmall = -1, httpsLarge = -1;
    if (go && haveWifi) {
        status(2, "3/6 HTTPS GETs...");
        httpStep("https_small", cfg::kVersionAsset, 4096, httpsSmall);
        // firmware.bin is far bigger: the body stops at 32 KB ("capped").
        httpStep("https_large", cfg::kFirmwareAsset, 32 * 1024, httpsLarge);
        go = settle(2000);
        beginStep();
        endStep("after_https");
    }

    // 4. Wi-Fi off again: does the memory come back?
    Snap s4 = s0;
    if (go) {
        status(3, "4/6 Wi-Fi off...");
        beginStep();
        wifi_setup::off();
        go = settle(2000);
        s4 = endStep("wifi_off");
    }

    // 5. The test app at each network level.
    const Network levels[3]  = {Network::None, Network::Wifi, Network::Https};
    const char *names[3]     = {"none", "wifi", "https"};
    const char *steps[3]     = {"app_none", "app_wifi", "app_https"};
    uint32_t appMin[3]       = {0, 0, 0};
    uint32_t appLimit[3]     = {0, 0, 0};
    if (go && haveApp) {
        for (int i = 0; i < 3 && !s_cancel; i++) {
            appMin[i] = appStep(levels[i], names[i], steps[i], haveWifi, appLimit[i]);
            ui::screen("Memory report");
            ui::footer("Fn+Esc stop");
            status(0, String("5/6 Test app, ") + names[i] + ": min " + kb(appMin[i]));
        }
    } else if (go) {
        writeLine("step,app,0,0,0,0,0,0,0,apps/memtest not on the card\n");
    }

    // 6. Back to what the home screen wants.
    status(4, "6/6 Done");
    net_policy::afterApp();
    beginStep();
    endStep("end", s_cancel ? "stopped by user" : "");
    writeTasks("end");
    s_file.close();

    // Summary.
    ui::screen("Memory report");
    status(0, "Base free " + kb(s0.free) + " big " + kb(s0.largest));
    status(1, haveWifi ? "Wi-Fi " + kb((int32_t)s0.free - (int32_t)s1.free) + " HTTPS peak " + kb(httpsSmall) +
                             "/" + kb(httpsLarge)
                       : String("Wi-Fi not connected"));
    status(2, "Wi-Fi off: " + kb((int32_t)s0.free - (int32_t)s4.free) + " not back, big " +
                  kb(s4.largest));
    if (haveApp && appLimit[0])
        status(3, "App min " + kb(appMin[0]) + "/" + kb(appMin[1]) + "/" + kb(appMin[2]) +
                      " (n/w/h)");
    else
        status(3, haveApp ? "Test app not run" : "No apps/memtest", TFT_YELLOW);
    status(4, path.substring(path.lastIndexOf('/') + 1), TFT_LIGHTGREY);
    ui::footer(s_cancel ? "Stopped. Any key" : "Any key");
    ui::waitForKey(120000);
}

}  // namespace memreport
