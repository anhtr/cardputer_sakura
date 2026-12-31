// Event log: one CSV row each time something happens to the hardware (screen
// off/on, backlight level, Wi-Fi on/off/connect/disconnect, a USB host
// appearing or going away, the clock being set, an app starting or exiting,
// the LED going on or off (ADR 0027), battery_low and power_off (ADR 0026),
// an app's low-level backlight and panel changes (ADR 0032), and its CPU
// clock and light sleep (`cpu`, ADR 0033), its Wi-Fi radio settings
// (`wifi_radio`, ADR 0034), the LoRa radio's settings and each packet it
// starts to send (`lora`, `lora_tx`, ADR 0036), and the GPS receiver's settings
// (`gps`) and startup check (`gps_limit`, ADR 0039; never a position, because
// these files are synced), and its orbit data option and downloads
// (`gps_orbits`, ADR 0040), and the microphone's settings and each clip it records
// (`mic`, `mic_clip`, ADR 0042; never what was heard), and ESP-NOW going on and
// off (`espnow`, ADR 0052).
// Only events the firmware sees happen, never states or guesses: charging is
// not logged, because the Cardputer can only guess it from the voltage
// (battery_detect.h). ADR 0021.
//
// One file per boot, /files_sakura/logs/events/log_events_<boot>[-<UTC date>].csv
// (sakura_files.h), columns in event_format.h. Line it up with the device
// log by boot and uptime. Its own switch in Settings, off by default.
//
// log() can be called from any task (not an interrupt). It only queues the
// event; the battery task writes the queue to the SD card (flush()), so a
// screen toggle never waits on the card. If the queue fills up, events are
// dropped and an "events_dropped" row says how many.
#pragma once

namespace events {

// Reads the switch and starts listening to Wi-Fi. main.cpp calls it before
// wifi_setup::start(), so the boot's wifi_on is logged. Events wait in the
// queue until the battery task starts in app_setup().
void begin();

bool logging();
void setLogging(bool on);  // saved across restarts; logs log_on / log_off

// Queues one event. `name`: a short word like "screen_off" (19 characters at
// most). `detail`: anything that says more, or "".
void log(const char *name, const char *detail = "");

// What the device is doing ("launcher", "app:snake", ...) and the running
// app's version ("" when no app runs). Logs an "activity" event when it
// changes; every later row carries it. device_log::setActivity() calls this.
void setActivity(const char *what, const char *appVersion);

// Writes queued events to the SD card. Called by the battery task. True if
// the queue is empty afterwards (all written, or nothing was queued).
bool flush();

}  // namespace events
