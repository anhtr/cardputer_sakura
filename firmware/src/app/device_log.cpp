#include "device_log.h"

#include <Preferences.h>
#include <SD.h>
#include <WiFi.h>
#include <driver/usb_serial_jtag.h>
#include <esp_bt.h>
#include <esp_heap_caps.h>
#include <time.h>

#include "../system/storage.h"
#include "event_format.h"
#include "events.h"
#include "memreport.h"
#include "screen_off.h"
#include "sakura_files.h"

namespace device_log {

namespace {

constexpr uint32_t kUsbMs = 1000;  // how often to look for a USB host
// The switch's key from when this was the battery log (ADR 0020), kept so
// the setting stays as the owner left it.
constexpr const char *kPrefs = "battery";
constexpr const char *kKey   = "log";

SemaphoreHandle_t s_lock = nullptr;
volatile bool s_logging  = false;
char s_activity[32]      = "launcher";
char s_appVersion[24]    = "";
String s_path;  // this boot's file, once the first row is written

// What this minute saw, apart from the battery.
struct Minute {
    bool usbHost     = false;       // a USB host (a computer) was seen
    uint32_t heapLow = UINT32_MAX;  // lowest free internal heap
    uint32_t blSum   = 0;           // backlight level lit, summed over the samples
    uint32_t blCount = 0;
} s_min;

// The running app's low point (only while an app runs and the event log is
// on). s_appSampling: whether the last sample() tracked it, so the low point
// restarts when the event log comes back on mid-app.
bool s_inApp             = false;
bool s_appSampling       = false;
uint32_t s_appHeapLow    = UINT32_MAX;
uint32_t s_appLargestLow = UINT32_MAX;

uint32_t s_usbNext = 0;
int s_usbWas       = -1;  // -1: not looked yet (being plugged in at boot is no event)

void lock() { xSemaphoreTake(s_lock, portMAX_DELAY); }
void unlock() { xSemaphoreGive(s_lock); }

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

bool writeRow(const char *line, unsigned boot) {
    if (!storage::mounted()) return false;
    if (!s_path.length()) {
        // First row of this boot: a new file, never one that exists.
        char date[16];
        utcNow(date, sizeof(date), "-%Y-%m-%d");
        char base[96];
        snprintf(base, sizeof(base), "%s/log_device_%05u%s", sakura_files::kDeviceLogs, boot, date);
        if (!SD.exists(sakura_files::kDeviceLogs)) storage::makeDirs(sakura_files::kDeviceLogs);
        String path = sakura_files::freshName(base, ".csv");
        File f      = SD.open(path, FILE_WRITE);
        if (!f) return false;
        f.print("boot,uptime_s,utc,avg_mv,min_mv,max_mv,bad_reads,pct,phase,drain_pct_h,"
                "drain_level,charging,batt_off,usb_host,wireless,fw_version,activity,"
                "app_version,heap_free,heap_min_minute,heap_min_boot,heap_largest,backlight_avg\n");
        f.close();
        s_path = path;
    }
    File f = SD.open(s_path, FILE_APPEND);
    if (!f) return false;
    size_t len = strlen(line);
    bool ok    = f.print(line) == len;
    f.close();
    return ok;
}

}  // namespace

void begin() {
    if (s_lock) return;
    s_lock = xSemaphoreCreateMutex();
    Preferences p;
    p.begin(kPrefs, true);
    s_logging = p.getBool(kKey, false);
    p.end();
}

bool logging() { return s_logging; }

void setLogging(bool on) {
    if (s_lock && on && !s_logging) {
        // Numbers start now, not with samples from before it was turned off.
        lock();
        s_min = Minute();
        unlock();
    }
    s_logging = on;
    Preferences p;
    p.begin(kPrefs, false);
    p.putBool(kKey, on);
    p.end();
}

void setActivity(const char *what, const char *appVersion) {
    if (!s_lock) return;
    bool startApp = strncmp(what, "app:", 4) == 0;
    char exitDetail[40] = "";
    lock();
    if (s_inApp && s_appHeapLow != UINT32_MAX) {
        // Every activity change ends the app that was running (an app gone
        // within 10 ms has no sample and no row).
        snprintf(exitDetail, sizeof(exitDetail), "heap_min=%u largest_min=%u",
                 (unsigned)s_appHeapLow, (unsigned)s_appLargestLow);
    }
    s_inApp         = startApp;
    s_appHeapLow    = UINT32_MAX;
    s_appLargestLow = UINT32_MAX;
    strncpy(s_activity, what, sizeof(s_activity) - 1);
    s_activity[sizeof(s_activity) - 1] = 0;
    strncpy(s_appVersion, appVersion, sizeof(s_appVersion) - 1);
    s_appVersion[sizeof(s_appVersion) - 1] = 0;
    events::sanitize(s_activity);  // commas would break the CSV columns
    events::sanitize(s_appVersion);
    unlock();
    // Before the activity change, so the row still names the app.
    if (exitDetail[0]) events::log("app_exit", exitDetail);
    events::setActivity(what, appVersion);
}

void sample(uint32_t now) {
    if (!s_lock) return;
    // Measure only what a log that is on will write (ADR 0022). A log turned
    // on part way covers only the time since.
    bool devOn = s_logging;
    bool evOn  = events::logging();
    if (!devOn && !evOn) {
        s_usbWas = -1;  // a change while both were off is not an event
        lock();
        s_appSampling = false;
        unlock();
        return;
    }
    lock();
    bool app = s_inApp && evOn;
    if (app && !s_appSampling) {
        // The event log just came on mid-app: start the low point now.
        s_appHeapLow    = UINT32_MAX;
        s_appLargestLow = UINT32_MAX;
    }
    s_appSampling = app;
    unlock();
    // A sum over the heap regions: a few microseconds.
    uint32_t heap    = devOn || app ? heap_caps_get_free_size(MALLOC_CAP_INTERNAL) : 0;
    // Walks each region's free lists: only for an app's low point.
    uint32_t largest = app ? heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL) : 0;
    uint8_t litLevel = devOn ? screen_off::litLevel() : 0;
    bool checkUsb    = (int32_t)(now - s_usbNext) >= 0;
    bool usb         = checkUsb && usb_serial_jtag_is_connected();  // a host is sending frames
    lock();
    if (devOn && heap < s_min.heapLow) s_min.heapLow = heap;
    if (app && s_inApp) {  // the app may have exited meanwhile
        if (heap < s_appHeapLow) s_appHeapLow = heap;
        if (largest < s_appLargestLow) s_appLargestLow = largest;
    }
    if (devOn && usb) s_min.usbHost = true;
    if (devOn) {
        s_min.blSum += litLevel;
        s_min.blCount++;
    }
    unlock();
    if (checkUsb) {
        s_usbNext = now + kUsbMs;
        if (s_usbWas >= 0 && usb != (bool)s_usbWas) events::log(usb ? "usb_host_on" : "usb_host_off");
        s_usbWas = usb;
    }
}

bool writeMinute(const Battery &b) {
    if (!s_lock) return true;
    lock();
    Minute m = s_min;
    s_min    = Minute();
    char activity[sizeof(s_activity)], appVersion[sizeof(s_appVersion)];
    memcpy(activity, s_activity, sizeof(activity));
    memcpy(appVersion, s_appVersion, sizeof(appVersion));
    unlock();
    if (!s_logging) return true;  // nothing to write

    unsigned boot = sakura_files::bootNumber();  // can read the SD card
    char utc[24], rate[12];
    utcNow(utc, sizeof(utc));
    if (b.drainPctH >= 0) snprintf(rate, sizeof(rate), "%.2f", b.drainPctH);
    else rate[0] = 0;
    memreport::Quick q = memreport::quick();
    // Turned on in the minute's last 10 ms: no sample yet.
    if (m.heapLow == UINT32_MAX) m.heapLow = q.free;
    // The backlight over the minute, 0..255 (0 while the screen is off).
    unsigned backlight = m.blCount ? (m.blSum + m.blCount / 2) / m.blCount : screen_off::litLevel();
    char line[320];
    snprintf(line, sizeof(line),
             "%u,%u,%s,%d,%d,%d,%d,%d,%s,%s,%d,%d,%d,%d,%s,%s,%s,%s,%u,%u,%u,%u,%u\n",
             boot, (unsigned)(millis() / 1000), utc, b.avgMv, b.minMv, b.maxMv, b.badReads,
             b.percent, b.phase, rate, b.drainLevel, b.charging ? 1 : 0, b.noBatt ? 1 : 0,
             m.usbHost ? 1 : 0, wireless(), FW_VERSION_NAME, activity, appVersion,
             (unsigned)q.free, (unsigned)m.heapLow, (unsigned)q.minBoot, (unsigned)q.largest, backlight);
    return writeRow(line, boot);
}

}  // namespace device_log
