#include "battery.h"

#include <M5Cardputer.h>
#include <Preferences.h>
#include <SD.h>
#include <WiFi.h>
#include <driver/usb_serial_jtag.h>
#include <esp_bt.h>
#include <esp_heap_caps.h>
#include <time.h>

#include "../system/storage.h"
#include "events.h"
#include "memreport.h"
#include "sakura_files.h"

namespace battery {

namespace {

constexpr uint32_t kReadMs   = 10;
constexpr uint32_t kRowMs    = 60000;
constexpr uint32_t kUsbMs    = 1000;  // how often to look for a USB host
constexpr const char *kPrefs = "battery";

SemaphoreHandle_t s_lock = nullptr;
TaskHandle_t s_task      = nullptr;
Detector s_det;
volatile int s_lastRaw = 0;
volatile bool s_logging = false;
char s_activity[32]    = "launcher";
char s_appVersion[24]  = "";
String s_logPath;  // this boot's log file, once the first row is written

// One minute of readings for the log.
struct Minute {
    float sum = 0;
    int good = 0, bad = 0, lo = 0, hi = 0;
    bool usbHost = false;  // a USB host (a computer) was seen this minute
    uint32_t heapLow = UINT32_MAX;  // lowest free internal heap seen this minute
} s_min;

void lock() { xSemaphoreTake(s_lock, portMAX_DELAY); }
void unlock() { xSemaphoreGive(s_lock); }

const char *phaseName(Phase p) {
    switch (p) {
        case Phase::High: return "H";
        case Phase::Mid: return "M";
        case Phase::Low: return "L";
        default: return "-";
    }
}

// "2026-11-29T01:01:00Z", or "" if the clock was not set (it is set from
// the internet once Wi-Fi connects; there is no clock chip).
void utcNow(char *out, size_t size, const char *format = "%Y-%m-%dT%H:%M:%SZ") {
    time_t t = time(nullptr);
    out[0]   = 0;
    if (t < 1700000000) return;
    struct tm tm;
    gmtime_r(&t, &tm);
    strftime(out, size, format, &tm);
}

// What radio is on: "none", "wifi" (connected), "wifi_on" (on, not
// connected), with "+bt" when Bluetooth is running.
const char *wireless() {
    bool bt   = esp_bt_controller_get_status() == ESP_BT_CONTROLLER_STATUS_ENABLED;
    bool on   = WiFi.getMode() != WIFI_OFF;
    bool conn = on && WiFi.status() == WL_CONNECTED;
    if (conn) return bt ? "wifi+bt" : "wifi";
    if (on) return bt ? "wifi_on+bt" : "wifi_on";
    return bt ? "bt" : "none";
}

void writeRow(const char *line) {
    if (!storage::mounted()) return;
    if (!s_logPath.length()) {
        // First row of this boot: a new file, never one that exists.
        char date[16];
        utcNow(date, sizeof(date), "-%Y-%m-%d");
        char base[96];
        snprintf(base, sizeof(base), "%s/log_fwbattery_%05u%s", sakura_files::kBatteryLogs,
                 (unsigned)sakura_files::bootNumber(), date);
        if (!SD.exists(sakura_files::kBatteryLogs)) storage::makeDirs(sakura_files::kBatteryLogs);
        s_logPath = sakura_files::freshName(base, ".csv");
        File f    = SD.open(s_logPath, FILE_WRITE);
        if (!f) {
            s_logPath = "";
            return;
        }
        f.print("boot,uptime_s,utc,avg_mv,min_mv,max_mv,bad_reads,pct,phase,drain_pct_h,"
                "drain_level,charging,batt_off,usb_host,wireless,fw_version,activity,"
                "app_version,heap_free,heap_min_minute,heap_min_boot,heap_largest\n");
        f.close();
    }
    File f = SD.open(s_logPath, FILE_APPEND);
    if (!f) return;
    f.print(line);
    f.close();
}

void task(void *) {
    uint32_t rowNext = millis() + kRowMs;
    uint32_t usbNext = 0;
    int usbWas       = -1;  // -1: not looked yet (being plugged in at boot is no event)
    TickType_t wake  = xTaskGetTickCount();
    for (;;) {
        int raw      = M5Cardputer.Power.getBatteryVoltage();
        uint32_t now = millis();
        s_lastRaw    = raw;
        // Free heap every 10 ms, for the minute's low point (issue #12). A
        // sum over the heap regions: a few microseconds.
        uint32_t heap = heap_caps_get_free_size(MALLOC_CAP_INTERNAL);

        char line[320];
        bool haveRow = false;
        // The boot number can need the SD card the first time: get it
        // before taking the lock.
        bool rowDue   = (int32_t)(now - rowNext) >= 0;
        unsigned boot = rowDue && s_logging ? sakura_files::bootNumber() : 0;
        lock();
        s_det.read(now, raw);
        if (heap < s_min.heapLow) s_min.heapLow = heap;
        if ((int32_t)(now - usbNext) >= 0) {
            usbNext = now + kUsbMs;
            bool usb = usb_serial_jtag_is_connected();  // a host is sending frames
            if (usb) s_min.usbHost = true;
            if (usbWas >= 0 && usb != (bool)usbWas) events::log(usb ? "usb_host_on" : "usb_host_off");
            usbWas = usb;
        }
        if (raw < 2500 || raw > 5000) {
            s_min.bad++;
        } else {
            if (s_min.good == 0 || raw < s_min.lo) s_min.lo = raw;
            if (s_min.good == 0 || raw > s_min.hi) s_min.hi = raw;
            s_min.sum += raw;
            s_min.good++;
        }
        if (rowDue) {
            rowNext = now + kRowMs;
            if (s_logging) {
                char utc[24], rate[12];
                utcNow(utc, sizeof(utc));
                if (s_det.drainPctH >= 0) snprintf(rate, sizeof(rate), "%.2f", s_det.drainPctH);
                else rate[0] = 0;
                memreport::Quick q = memreport::quick();
                snprintf(line, sizeof(line),
                         "%u,%u,%s,%d,%d,%d,%d,%d,%s,%s,%d,%d,%d,%d,%s,%s,%s,%s,%u,%u,%u,%u\n",
                         boot, (unsigned)(now / 1000), utc,
                         s_min.good ? (int)(s_min.sum / s_min.good) : 0, s_min.lo, s_min.hi,
                         s_min.bad, s_det.mv > 0 ? s_det.percent() : 0, phaseName(s_det.phase),
                         rate, s_det.drainLevel, s_det.charging ? 1 : 0, s_det.noBatt ? 1 : 0,
                         s_min.usbHost ? 1 : 0, wireless(), FW_VERSION_NAME, s_activity,
                         s_appVersion, (unsigned)q.free, (unsigned)s_min.heapLow,
                         (unsigned)q.minBoot, (unsigned)q.largest);
                haveRow = true;
            }
            s_min = Minute();
        }
        unlock();

        if (haveRow) writeRow(line);  // outside the lock: SD can be slow
        events::flush();               // the event log's queue, also SD
        vTaskDelayUntil(&wake, pdMS_TO_TICKS(kReadMs));
        if ((int32_t)(xTaskGetTickCount() - wake) > 0) wake = xTaskGetTickCount();
    }
}

}  // namespace

void begin() {
    if (s_task) return;
    s_lock = xSemaphoreCreateMutex();

    sakura_files::countBoot();
    Preferences p;
    p.begin(kPrefs, true);
    s_logging = p.getBool("log", false);
    p.end();

    // The log's UTC column comes from the clock, which clock_sync sets once
    // Wi-Fi is up.

    // Core 0, low priority: it sleeps between readings and never blocks the
    // launcher or an app on core 1.
    // 7 KB of stack: writing a log row opens files on the SD card and, the
    // first time, reads and writes the boot count; the event log's rows are
    // written here too.
    xTaskCreatePinnedToCore(task, "battery", 7168, nullptr, 1, &s_task, 0);
}

bool running() { return s_task != nullptr; }

State state() {
    State st{};
    if (!s_lock) return st;
    lock();
    st.mv       = s_det.mv;
    st.percent  = s_det.percent();
    st.phase    = s_det.phase;
    st.charging = s_det.charging;
    st.noBatt   = s_det.noBatt;
    st.drainPctH  = s_det.drainPctH;
    st.drainLevel = s_det.drainLevel;
    st.version  = s_det.version;
    unlock();
    return st;
}

int lastRawMv() {
    if (!running()) return M5Cardputer.Power.getBatteryVoltage();
    return s_lastRaw;
}

bool logging() { return s_logging; }

void setLogging(bool on) {
    s_logging = on;
    Preferences p;
    p.begin(kPrefs, false);
    p.putBool("log", on);
    p.end();
}

void setActivity(const char *what, const char *appVersion) {
    if (!s_lock) return;
    lock();
    strncpy(s_activity, what, sizeof(s_activity) - 1);
    s_activity[sizeof(s_activity) - 1] = 0;
    strncpy(s_appVersion, appVersion, sizeof(s_appVersion) - 1);
    s_appVersion[sizeof(s_appVersion) - 1] = 0;
    // Commas would break the CSV columns.
    for (char *c = s_activity; *c; c++) {
        if (*c == ',') *c = ' ';
    }
    for (char *c = s_appVersion; *c; c++) {
        if (*c == ',') *c = ' ';
    }
    unlock();
    events::setActivity(what, appVersion);
}

}  // namespace battery
