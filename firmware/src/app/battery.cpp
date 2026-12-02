#include "battery.h"

#include <M5Cardputer.h>

#include "device_log.h"
#include "events.h"
#include "sakura_files.h"

namespace battery {

namespace {

constexpr uint32_t kReadMs = 10;
constexpr uint32_t kRowMs  = 60000;

SemaphoreHandle_t s_lock = nullptr;
TaskHandle_t s_task      = nullptr;
Detector s_det;
volatile int s_lastRaw = 0;
// writeNow(): write the minute so far, then say it is done (the task's next
// SD write would otherwise wait for the minute to end).
volatile bool s_rowNow  = false;
volatile bool s_rowDone = false;
volatile bool s_rowOk   = false;  // both were written

// One minute of readings for the device log.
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

void task(void *) {
    uint32_t rowNext = millis() + kRowMs;
    TickType_t wake  = xTaskGetTickCount();
    for (;;) {
        int raw      = M5Cardputer.Power.getBatteryVoltage();
        uint32_t now = millis();
        s_lastRaw    = raw;
        device_log::sample(now);  // heap, USB host

        bool rowNow = s_rowNow;
        bool rowDue = rowNow || (int32_t)(now - rowNext) >= 0;
        device_log::Battery row{};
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
        if (rowDue) {
            rowNext        = now + kRowMs;
            row.avgMv      = s_min.good ? (int)(s_min.sum / s_min.good) : 0;
            row.minMv      = s_min.lo;
            row.maxMv      = s_min.hi;
            row.badReads   = s_min.bad;
            row.percent    = s_det.mv > 0 ? s_det.percent() : 0;
            row.phase      = phaseName(s_det.phase);
            row.drainPctH  = s_det.drainPctH;
            row.drainLevel = s_det.drainLevel;
            row.charging   = s_det.charging;
            row.noBatt     = s_det.noBatt;
            s_min          = Minute();
        }
        unlock();

        bool rowOk = !rowDue || device_log::writeMinute(row);  // outside the lock: SD can be slow
        bool evOk  = events::flush();                           // the event log's queue, also SD
        if (rowNow) {
            s_rowOk   = rowOk && evOk;
            s_rowNow  = false;
            s_rowDone = true;  // tried both: no SD write in progress now
        }
        vTaskDelayUntil(&wake, pdMS_TO_TICKS(kReadMs));
        if ((int32_t)(xTaskGetTickCount() - wake) > 0) wake = xTaskGetTickCount();
    }
}

}  // namespace

void begin() {
    if (s_task) return;
    s_lock = xSemaphoreCreateMutex();

    sakura_files::countBoot();
    device_log::begin();

    // Core 0, low priority: it sleeps between readings and never blocks the
    // launcher or an app on core 1.
    // 7 KB of stack: writing a device log row opens files on the SD card and,
    // the first time, reads and writes the boot count; the event log's rows
    // are written here too.
    xTaskCreatePinnedToCore(task, "battery", 7168, nullptr, 1, &s_task, 0);
}

bool running() { return s_task != nullptr; }

bool writeNow(uint32_t timeoutMs) {
    if (!s_task) return false;
    s_rowDone = false;
    s_rowNow  = true;
    uint32_t start = millis();
    while (!s_rowDone && millis() - start < timeoutMs) delay(5);
    return s_rowDone && s_rowOk;
}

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

}  // namespace battery
