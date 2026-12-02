// Device log: one CSV row a minute with everything the firmware measures over
// time (ADR 0022). Today: the battery (from battery.cpp), the internal heap,
// the radios, a USB host, and what the device is doing. New measurements get a
// column here rather than a log of their own.
//
// One file per boot, /files_sakura/logs/device/log_device_<boot>[-<UTC date>].csv
// (sakura_files.h). Line it up with the event log (events.h) by boot and
// uptime. Its own switch in Settings, off by default.
//
// Also tracks each app's low point: while an app runs, the lowest free
// internal heap and the smallest largest-free-block seen (sampled every
// 10 ms, only while the event log is on). When the app exits, the event log
// gets an "app_exit" row with both.
//
// The battery task (battery.cpp) drives it: it calls sample() every 10 ms and
// writeMinute() once a minute. Nothing here reads the battery ADC.
#pragma once
#include <Arduino.h>

namespace device_log {

// Reads the switch. battery::begin() calls it before starting its task.
void begin();

// Saved across restarts; off by default.
bool logging();
void setLogging(bool on);

// What the device is doing ("launcher", "app:snake", ...) and the running
// app's version ("" when no app runs). Every row carries both. An activity
// that starts with "app:" starts an app's low-point tracking; the next
// activity ends it and logs "app_exit". Also passed on to the event log.
void setActivity(const char *what, const char *appVersion = "");

// Called every 10 ms by the battery task: samples the heap, and the USB host
// once a second. Only what a log that is on will write: nothing with both
// logs off, the app low point only with the event log on.
void sample(uint32_t now);

// One minute of battery readings, from battery.cpp.
struct Battery {
    int avgMv, minMv, maxMv, badReads, percent;
    const char *phase;  // "H", "M", "L" or "-"
    float drainPctH;    // -1 = not known yet
    int drainLevel;
    bool charging, noBatt;
};

// Called once a minute by the battery task, holding no lock (it may write the
// SD card). Ends the minute, and writes its row when logging is on.
// True if written, or if the log is off (nothing to write).
bool writeMinute(const Battery &b);

}  // namespace device_log
