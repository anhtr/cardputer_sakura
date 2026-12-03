// Wi-Fi radio settings for apps (issue #52, ADR 0034): to measure what the
// transmit power, power save mode, protocol and bandwidth do to signal, speed
// and drain.
//
// Turning the radio on and off stays with wifi_setup (ADR 0017); this file
// only changes the settings of a radio that is already on, and takes the
// readings. Undo: every setting here lives in the Wi-Fi driver and in the
// station config that WiFi.begin() writes afresh on each join, so restore()
// turns the radio off (wifi_setup::off() frees the driver) if the app changed
// anything. net_policy::afterApp() then starts it again as the home screen
// wants, with the firmware's own settings. api::cleanup() calls restore(), so
// the updater and app sync (which only run outside apps) never see the app's
// settings.
#pragma once

#include <stdint.h>

namespace wifi_lab {

constexpr int kMinTxQuarterDbm = 8;   // 2 dBm: the lowest esp_wifi_set_max_tx_power takes
constexpr int kMaxTxQuarterDbm = 84;  // 21 dBm: the highest
constexpr int kMaxListen       = 100; // beacons
constexpr uint32_t kMaxDownload  = 1024 * 1024;
constexpr uint32_t kDownloadMs   = 10000;  // a download stops after this long
constexpr uint32_t kMaxPingMs    = 2000;

// The setters return false with `err` ("wi-fi is off", or the driver's error
// name) and change nothing.
bool setTxPower(int quarterDbm, const char *&err);  // kMin..kMaxTxQuarterDbm
bool setPowerSave(int mode, const char *&err);      // 0 none, 1 min modem, 2 max modem
bool setProtocol(int proto, const char *&err);      // 0 b, 1 bg, 2 bgn
bool setBandwidth(int mhz, const char *&err);       // 20 or 40
bool setListenInterval(int beacons, const char *&err);  // 1..kMaxListen
// Leaves and joins the same network again, so the protocol, bandwidth and
// listen interval (sent when joining) take effect.
bool reconnect(const char *&err);

// The radio, through wifi_setup. on() starts joining in the background.
// It refuses while the CPU is below 80 MHz (ADR 0033).
bool radioOn(const char *&err);
void radioOff();

struct Info {
    bool on, connected;
    char ssid[33];
    int rssi, channel, linkBw;  // the link: dBm, channel, 20 or 40 MHz
    char phy[4];                 // negotiated: "b", "g", "n", "ax", "?" or ""
    int txQuarterDbm;            // the setting, in 0.25 dBm (-1 when off)
    int ps;                      // -1 when off
    int protocol;                // -1 when off, or a mix the app can't set
    int bandwidth;               // 20 or 40, 0 when off
    int listen;                  // beacons (3 when the config says 0, the default)
    uint32_t ip, gateway;
    // The link since the app started (resetStats()), from Wi-Fi events:
    uint32_t drops;       // disconnects, not counting the device leaving on purpose
    uint32_t joins;       // connections that got an address
    int lastReason;       // the last disconnect's reason code (802.11), 0 if none
    uint32_t rejoinMs;    // the last time from losing the link (or the radio
                          // starting) to having an address again, 0 if none yet
};
Info info();

// Zeroes the link counters; api::registerAll() calls it as each app starts.
// The first call also starts listening to Wi-Fi events.
void resetStats();

// Scan without leaving the network (connected only). start: false with
// `err` if not connected or a scan is running. result: -1 while running,
// -2 failed or none started, else the count (at most `max`), strongest first.
struct Net {
    char ssid[33];
    int rssi, channel;
};
bool scanStart(const char *&err);
int scanResult(Net *out, int max);

// One ICMP echo to `ip` (the gateway when 0). False with `err` on a timeout.
bool ping(uint32_t ip, uint32_t timeoutMs, uint32_t &us, const char *&err);

// Time to look up `host` and open a TCP connection to it.
bool tcpConnect(const char *host, uint16_t port, uint32_t &dnsUs, uint32_t &tcpUs, const char *&err);

// GET `url` (redirects followed) and read up to `maxBytes` of the body,
// throwing it away; the body stops kDownloadMs after the start. Before the
// body, at most one redirect and per hop 2 s to connect, 3 s for TLS and
// 2.5 s for a reply: about 15 s in the worst case. headMs: until the headers (DNS,
// TLS, redirects); bodyMs: reading the body.
struct Download {
    int status;
    uint32_t bytes, headMs, bodyMs;
};
bool download(const char *url, uint32_t maxBytes, Download &out, const char *&err);

// Puts the firmware's settings back if the app changed any (see the top of
// this file); logs it.
void restore();

// Once a loop: logs a `wifi_radio` event once a change settles (settle_log.h).
void tick();

}  // namespace wifi_lab
