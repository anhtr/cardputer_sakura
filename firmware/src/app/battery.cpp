#include "battery.h"

#include <M5Cardputer.h>
#include <Preferences.h>
#include <SD.h>
#include <WiFi.h>
#include <time.h>

#include "../system/storage.h"

namespace battery {

namespace {

constexpr uint32_t kReadMs   = 10;
constexpr uint32_t kRowMs    = 60000;
constexpr const char *kDir   = "/battery";
constexpr const char *kFile  = "/battery/log.csv";
constexpr const char *kPrefs = "battery";

SemaphoreHandle_t s_lock = nullptr;
TaskHandle_t s_task      = nullptr;
Detector s_det;
volatile int s_lastRaw = 0;
volatile bool s_logging = false;
char s_activity[32]    = "launcher";
uint32_t s_boot        = 0;

// One minute of readings for the log.
struct Minute {
    float sum = 0;
    int good = 0, bad = 0, lo = 0, hi = 0;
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

void writeRow(const char *line) {
    if (!storage::mounted()) return;
    if (!SD.exists(kDir)) storage::makeDirs(kDir);
    bool fresh = !SD.exists(kFile);
    File f     = SD.open(kFile, FILE_APPEND);
    if (!f) return;
    if (fresh) {
        f.print("boot,uptime_s,unix_time,avg_mv,min_mv,max_mv,bad_reads,"
                "phase,charging,batt_off,activity\n");
    }
    f.print(line);
    f.close();
}

void task(void *) {
    uint32_t rowNext = millis() + kRowMs;
    TickType_t wake  = xTaskGetTickCount();
    for (;;) {
        int raw      = M5Cardputer.Power.getBatteryVoltage();
        uint32_t now = millis();
        s_lastRaw    = raw;

        char line[160];
        bool haveRow = false;
        lock();
        s_det.read(now, raw);
        if (raw < 2500 || raw > 5000) {
            s_min.bad++;
        } else {
            if (s_min.good == 0 || raw < s_min.lo) s_min.lo = raw;
            if (s_min.good == 0 || raw > s_min.hi) s_min.hi = raw;
            s_min.sum += raw;
            s_min.good++;
        }
        if ((int32_t)(now - rowNext) >= 0) {
            rowNext = now + kRowMs;
            if (s_logging) {
                time_t t = time(nullptr);
                snprintf(line, sizeof(line), "%u,%u,%ld,%d,%d,%d,%d,%s,%d,%d,%s\n",
                         (unsigned)s_boot, (unsigned)(now / 1000),
                         t > 1700000000 ? (long)t : 0L,
                         s_min.good ? (int)(s_min.sum / s_min.good) : 0, s_min.lo, s_min.hi,
                         s_min.bad, phaseName(s_det.phase), s_det.charging ? 1 : 0,
                         s_det.noBatt ? 1 : 0, s_activity);
                haveRow = true;
            }
            s_min = Minute();
        }
        unlock();

        if (haveRow) writeRow(line);  // outside the lock: SD can be slow
        vTaskDelayUntil(&wake, pdMS_TO_TICKS(kReadMs));
        if ((int32_t)(xTaskGetTickCount() - wake) > 0) wake = xTaskGetTickCount();
    }
}

}  // namespace

void begin() {
    if (s_task) return;
    s_lock = xSemaphoreCreateMutex();

    Preferences p;
    p.begin(kPrefs, false);
    s_logging = p.getBool("log", false);
    s_boot    = p.getUInt("boots", 0) + 1;
    p.putUInt("boots", s_boot);
    p.end();

    // Real time for the log once Wi-Fi is up (UTC). Harmless without Wi-Fi.
    configTime(0, 0, "pool.ntp.org", "time.google.com");

    // Core 0, low priority: it sleeps between readings and never blocks the
    // launcher or an app on core 1.
    xTaskCreatePinnedToCore(task, "battery", 4096, nullptr, 1, &s_task, 0);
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

void setActivity(const char *what) {
    if (!s_lock) return;
    lock();
    strncpy(s_activity, what, sizeof(s_activity) - 1);
    s_activity[sizeof(s_activity) - 1] = 0;
    // Commas would break the CSV columns.
    for (char *c = s_activity; *c; c++) {
        if (*c == ',') *c = ' ';
    }
    unlock();
}

}  // namespace battery
