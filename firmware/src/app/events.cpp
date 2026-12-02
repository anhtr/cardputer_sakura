#include "events.h"

#include <Arduino.h>
#include <Preferences.h>
#include <SD.h>
#include <WiFi.h>
#include <esp_system.h>
#include <time.h>

#include "../system/storage.h"
#include "event_format.h"
#include "sakura_files.h"

namespace events {

namespace {

constexpr const char *kPrefs = "events";
// The battery task empties the queue every 10 ms, so it only fills up when
// the SD card stalls. Each entry is about 115 bytes of RAM.
constexpr int kQueue = 12;

struct Event {
    uint32_t ms, utc;
    char name[20];
    char detail[40];
    char activity[32];
    char appVersion[16];
};

SemaphoreHandle_t s_lock = nullptr;
volatile bool s_logging  = false;
Event s_queue[kQueue];
int s_head = 0, s_count = 0;
uint32_t s_dropped = 0;  // since the last row written
char s_activity[32]   = "launcher";
char s_appVersion[16] = "";
String s_path;  // this boot's file, once the first row is written

void lock() { xSemaphoreTake(s_lock, portMAX_DELAY); }
void unlock() { xSemaphoreGive(s_lock); }

void copy(char *dst, size_t size, const char *src) {
    strncpy(dst, src ? src : "", size - 1);
    dst[size - 1] = 0;
    sanitize(dst);
}

uint32_t utcNow() {
    time_t t = time(nullptr);
    return t < 1700000000 ? 0 : (uint32_t)t;  // no clock chip: 0 until set
}

// Caller holds the lock. Queues even while logging is off (for log_off).
void push(const char *name, const char *detail) {
    if (s_count == kQueue) {
        s_dropped++;
        return;
    }
    Event &e = s_queue[(s_head + s_count) % kQueue];
    e.ms     = millis();
    e.utc    = utcNow();
    copy(e.name, sizeof(e.name), name);
    copy(e.detail, sizeof(e.detail), detail);
    memcpy(e.activity, s_activity, sizeof(e.activity));
    memcpy(e.appVersion, s_appVersion, sizeof(e.appVersion));
    s_count++;
}

const char *resetReason() {
    switch (esp_reset_reason()) {
        case ESP_RST_POWERON: return "power_on";
        case ESP_RST_SW: return "software";
        case ESP_RST_PANIC: return "panic";
        case ESP_RST_INT_WDT:
        case ESP_RST_TASK_WDT:
        case ESP_RST_WDT: return "watchdog";
        case ESP_RST_DEEPSLEEP: return "deep_sleep";
        case ESP_RST_BROWNOUT: return "brownout";
        case ESP_RST_USB: return "usb";
        default: return "other";
    }
}

// Runs in the Arduino network event task.
void onWifi(arduino_event_id_t id, arduino_event_info_t info) {
    char d[40];
    switch (id) {
        case ARDUINO_EVENT_WIFI_STA_START: log("wifi_on"); break;
        case ARDUINO_EVENT_WIFI_STA_STOP: log("wifi_off"); break;
        case ARDUINO_EVENT_WIFI_STA_CONNECTED: {
            const auto &c = info.wifi_sta_connected;
            int len       = c.ssid_len < 32 ? c.ssid_len : 32;
            snprintf(d, sizeof(d), "%.*s", len, (const char *)c.ssid);
            log("wifi_connected", d);
            break;
        }
        case ARDUINO_EVENT_WIFI_STA_DISCONNECTED:
            snprintf(d, sizeof(d), "reason %u", (unsigned)info.wifi_sta_disconnected.reason);
            log("wifi_disconnected", d);
            break;
        case ARDUINO_EVENT_WIFI_STA_GOT_IP: log("wifi_got_ip"); break;
        case ARDUINO_EVENT_WIFI_STA_LOST_IP: log("wifi_lost_ip"); break;
        case ARDUINO_EVENT_WIFI_SCAN_DONE:
            snprintf(d, sizeof(d), "%u networks", (unsigned)info.wifi_scan_done.number);
            log("wifi_scan_done", d);
            break;
        default: break;
    }
}

}  // namespace

void begin() {
    if (s_lock) return;
    s_lock = xSemaphoreCreateMutex();
    Preferences p;
    p.begin(kPrefs, true);
    s_logging = p.getBool("log", false);
    p.end();
    if (s_logging) log("boot", resetReason());
    // The Wi-Fi driver's own events, so wifi_setup.cpp needs no change. The
    // clock: clock_sync.cpp logs clock_set.
    WiFi.onEvent(onWifi);
}

bool logging() { return s_logging; }

void setLogging(bool on) {
    if (!s_lock || on == s_logging) return;
    Preferences p;
    p.begin(kPrefs, false);
    p.putBool("log", on);
    p.end();
    lock();
    if (on) {
        s_logging = true;
        push("log_on", "");
    } else {
        push("log_off", "");  // flush() still writes it
        s_logging = false;
    }
    unlock();
}

void log(const char *name, const char *detail) {
    if (!s_lock || !s_logging) return;  // cheap way out while the switch is off
    lock();
    if (s_logging) push(name, detail);  // again under the lock: never after log_off
    unlock();
}

void setActivity(const char *what, const char *appVersion) {
    if (!s_lock) return;
    char a[sizeof(s_activity)], v[sizeof(s_appVersion)];
    copy(a, sizeof(a), what);
    copy(v, sizeof(v), appVersion);
    lock();
    if (strcmp(a, s_activity) || strcmp(v, s_appVersion)) {
        memcpy(s_activity, a, sizeof(a));
        memcpy(s_appVersion, v, sizeof(v));
        if (s_logging) push("activity", a);
    }
    unlock();
}

// Opens this boot's file for appending, making it (with the header) the
// first time. Returns a closed File on failure.
static File openLog(unsigned boot) {
    if (!s_path.length()) {
        // A new file, never one that exists.
        char date[16] = "";
        time_t t      = time(nullptr);
        if (t >= 1700000000) {
            struct tm tm;
            gmtime_r(&t, &tm);
            strftime(date, sizeof(date), "-%Y-%m-%d", &tm);
        }
        char base[96];
        snprintf(base, sizeof(base), "%s/log_events_%05u%s", sakura_files::kEventLogs, boot, date);
        if (!SD.exists(sakura_files::kEventLogs)) storage::makeDirs(sakura_files::kEventLogs);
        String path = sakura_files::freshName(base, ".csv");
        File h      = SD.open(path, FILE_WRITE);
        if (!h) return File();
        size_t n = strlen(kHeader);
        bool ok  = h.print(kHeader) == n;
        h.close();
        if (!ok) return File();
        s_path = path;
    }
    return SD.open(s_path, FILE_APPEND);
}

bool flush() {
    if (!s_lock) return true;
    lock();
    bool any = s_count > 0 || s_dropped > 0;
    unlock();
    if (!any) return true;
    if (!storage::mounted()) return false;  // kept until there is a card
    unsigned boot = sakura_files::bootNumber();  // can read the card: no lock held
    File f        = openLog(boot);
    if (!f) return false;  // the queue keeps the events; the next call tries again
    bool ok = true;

    // An event leaves the queue only once its row is written. If the card
    // fails, it stays, and new events past the queue's size are counted in
    // s_dropped, which is written (and cleared) the same way.
    for (;;) {
        Event e;
        lock();
        uint32_t dropped = s_dropped;
        bool have        = s_count > 0;
        if (have) e = s_queue[s_head];
        unlock();
        if (!have && !dropped) break;

        char line[200];
        if (dropped) {
            // Before the next event, so the gap shows where it was.
            char n[16];
            snprintf(n, sizeof(n), "%u", (unsigned)dropped);
            Row r{boot, (uint32_t)millis(), utcNow(), "events_dropped", n, FW_VERSION_NAME, "", ""};
            int len = formatRow(line, sizeof(line), r);
            if (len && f.print(line) != (size_t)len) {
                ok = false;
                break;
            }
            lock();
            s_dropped -= dropped;  // more may have been dropped meanwhile
            unlock();
        }
        if (have) {
            Row r{boot, e.ms, e.utc, e.name, e.detail, FW_VERSION_NAME, e.activity, e.appVersion};
            int len = formatRow(line, sizeof(line), r);
            if (len && f.print(line) != (size_t)len) {
                ok = false;
                break;
            }
            // Only flush() takes entries out, so the head is still `e`.
            lock();
            s_head = (s_head + 1) % kQueue;
            s_count--;
            unlock();
        }
    }
    f.close();
    return ok;
}

}  // namespace events
