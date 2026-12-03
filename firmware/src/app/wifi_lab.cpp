#include "wifi_lab.h"

#include <Arduino.h>
#include <HTTPClient.h>
#include <NetworkClientSecure.h>
#include <WiFi.h>
#include <esp_timer.h>
#include <esp_wifi.h>
#include <lwip/icmp.h>
#include <lwip/inet_chksum.h>
#include <lwip/ip.h>
#include <lwip/sockets.h>

#include "../system/boot_guard.h"
#include "../system/config.h"
#include "../system/wifi_setup.h"
#include "cpu_lab.h"
#include "events.h"
#include "settle_log.h"

namespace wifi_lab {

namespace {

constexpr uint32_t kWifiMinMhz = 80;  // ADR 0033

bool s_dirty   = false;  // a setting changed since the radio last started
bool s_started = false;  // the log has its baseline
settle_log::SettleLog s_log;

const char *const kPs[]    = {"none", "min", "max"};
const char *const kProto[] = {"b", "bg", "bgn"};
const uint8_t kProtoBits[] = {
    WIFI_PROTOCOL_11B,
    WIFI_PROTOCOL_11B | WIFI_PROTOCOL_11G,
    WIFI_PROTOCOL_11B | WIFI_PROTOCOL_11G | WIFI_PROTOCOL_11N,
};

// "tx 8.5 ps max li 3 bgn 20", or "off" (fits settle_log::kTextMax).
void describe(char *d, size_t n) {
    Info i = info();
    if (!i.on) {
        snprintf(d, n, "off");
        return;
    }
    snprintf(d, n, "tx %d.%02d ps %s li %d %s %d", i.txQuarterDbm / 4, (i.txQuarterDbm % 4) * 25,
             i.ps >= 0 && i.ps <= 2 ? kPs[i.ps] : "?", i.listen,
             i.protocol >= 0 ? kProto[i.protocol] : "?", i.bandwidth);
}

// Before each change, so the baseline is what the app found.
void beforeChange() {
    if (s_started) return;
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    s_log.baseline(d);
    s_started = true;
}

bool check(esp_err_t rc, const char *&err) {
    if (rc == ESP_OK) {
        s_dirty = true;
        s_log.changed(millis());
        return true;
    }
    err = rc == ESP_ERR_WIFI_NOT_INIT || rc == ESP_ERR_WIFI_NOT_STARTED ? "wi-fi is off" : esp_err_to_name(rc);
    return false;
}

bool needOn(const char *&err) {
    if (wifi_setup::isOn()) return true;
    err = "wi-fi is off";
    return false;
}

// Link counters, written by the Wi-Fi event task (onWifi), read by the app.
volatile uint32_t s_drops = 0, s_joins = 0, s_rejoinMs = 0, s_downAt = 0;
volatile int s_lastReason = 0;
bool s_listening = false;

void onWifi(arduino_event_id_t id, arduino_event_info_t info) {
    uint32_t now = millis();
    switch (id) {
        case ARDUINO_EVENT_WIFI_STA_START: s_downAt = now ? now : 1; break;
        case ARDUINO_EVENT_WIFI_STA_STOP: s_downAt = 0; break;  // no join pending any more
        case ARDUINO_EVENT_WIFI_STA_DISCONNECTED: {
            uint8_t reason = info.wifi_sta_disconnected.reason;
            s_lastReason   = reason;
            if (reason != WIFI_REASON_ASSOC_LEAVE) s_drops = s_drops + 1;  // not a reconnect() of ours
            if (!s_downAt) s_downAt = now ? now : 1;  // the first of a run of failed attempts
            break;
        }
        case ARDUINO_EVENT_WIFI_STA_GOT_IP:
            s_joins = s_joins + 1;
            if (s_downAt) s_rejoinMs = now - s_downAt;
            s_downAt = 0;
            break;
        default: break;
    }
}

uint32_t elapsedUs(int64_t t0) { return (uint32_t)(esp_timer_get_time() - t0); }

}  // namespace

bool setTxPower(int q, const char *&err) {
    if (!needOn(err)) return false;
    if (q < kMinTxQuarterDbm || q > kMaxTxQuarterDbm) {
        err = "out of range";
        return false;
    }
    beforeChange();
    return check(esp_wifi_set_max_tx_power((int8_t)q), err);
}

bool setPowerSave(int mode, const char *&err) {
    if (!needOn(err)) return false;
    static const wifi_ps_type_t kTypes[] = {WIFI_PS_NONE, WIFI_PS_MIN_MODEM, WIFI_PS_MAX_MODEM};
    if (mode < 0 || mode > 2) {
        err = "out of range";
        return false;
    }
    beforeChange();
    return check(esp_wifi_set_ps(kTypes[mode]), err);
}

bool setProtocol(int proto, const char *&err) {
    if (!needOn(err)) return false;
    if (proto < 0 || proto > 2) {
        err = "out of range";
        return false;
    }
    beforeChange();
    return check(esp_wifi_set_protocol(WIFI_IF_STA, kProtoBits[proto]), err);
}

bool setBandwidth(int mhz, const char *&err) {
    if (!needOn(err)) return false;
    if (mhz != 20 && mhz != 40) {
        err = "out of range";
        return false;
    }
    beforeChange();
    return check(esp_wifi_set_bandwidth(WIFI_IF_STA, mhz == 40 ? WIFI_BW_HT40 : WIFI_BW_HT20), err);
}

bool setListenInterval(int beacons, const char *&err) {
    if (!needOn(err)) return false;
    if (beacons < 1 || beacons > kMaxListen) {
        err = "out of range";
        return false;
    }
    wifi_config_t conf;
    esp_err_t rc = esp_wifi_get_config(WIFI_IF_STA, &conf);
    if (rc != ESP_OK) return check(rc, err);
    beforeChange();
    conf.sta.listen_interval = (uint16_t)beacons;
    return check(esp_wifi_set_config(WIFI_IF_STA, &conf), err);
}

bool reconnect(const char *&err) {
    if (!needOn(err)) return false;
    if (!WiFi.reconnect()) {
        err = "reconnect failed";
        return false;
    }
    return true;
}

bool radioOn(const char *&err) {
    if (cpu_lab::freqMhz() < kWifiMinMhz) {
        err = "cpu below 80 MHz";
        return false;
    }
    if (wifi_setup::isOn()) return true;
    if (!wifi_setup::start()) {
        err = "no saved network";
        return false;
    }
    s_dirty = false;  // a fresh driver: the firmware's own settings
    return true;
}

void radioOff() {
    wifi_setup::off();
    s_dirty = false;
}

void resetStats() {
    if (!s_listening) {
        WiFi.onEvent(onWifi);
        s_listening = true;
    }
    s_drops      = 0;
    s_joins      = 0;
    s_rejoinMs   = 0;
    s_lastReason = 0;
    // A join still pending counts from this app's start, not from before it.
    uint32_t now = millis();
    s_downAt     = wifi_setup::isOn() && !wifi_setup::isConnected() ? (now ? now : 1) : 0;
}

Info info() {
    Info i{};
    i.drops      = s_drops;
    i.joins      = s_joins;
    i.lastReason = s_lastReason;
    i.rejoinMs   = s_rejoinMs;
    i.txQuarterDbm = i.ps = i.protocol = -1;
    i.on           = wifi_setup::isOn();
    i.connected    = wifi_setup::isConnected();
    if (!i.on) return i;
    int8_t q = 0;
    if (esp_wifi_get_max_tx_power(&q) == ESP_OK) i.txQuarterDbm = q;
    wifi_ps_type_t ps;
    if (esp_wifi_get_ps(&ps) == ESP_OK) i.ps = ps == WIFI_PS_NONE ? 0 : ps == WIFI_PS_MIN_MODEM ? 1 : 2;
    uint8_t bits = 0;
    if (esp_wifi_get_protocol(WIFI_IF_STA, &bits) == ESP_OK) {
        bits &= WIFI_PROTOCOL_11B | WIFI_PROTOCOL_11G | WIFI_PROTOCOL_11N;
        for (int k = 0; k < 3; k++)
            if (bits == kProtoBits[k]) i.protocol = k;
    }
    wifi_bandwidth_t bw;
    if (esp_wifi_get_bandwidth(WIFI_IF_STA, &bw) == ESP_OK) i.bandwidth = bw == WIFI_BW_HT40 ? 40 : 20;
    wifi_config_t conf;
    i.listen = 3;
    if (esp_wifi_get_config(WIFI_IF_STA, &conf) == ESP_OK && conf.sta.listen_interval)
        i.listen = conf.sta.listen_interval;
    wifi_ap_record_t ap;
    if (i.connected && esp_wifi_sta_get_ap_info(&ap) == ESP_OK) {
        memcpy(i.ssid, ap.ssid, 32);
        i.ssid[32] = 0;
        i.rssi     = ap.rssi;
        i.channel  = ap.primary;
        // What this link negotiated (the phy_11* flags in `ap` are only what
        // the router supports).
        wifi_phy_mode_t mode;
        i.linkBw = 20;
        if (esp_wifi_sta_get_negotiated_phymode(&mode) == ESP_OK) {
            switch (mode) {
                case WIFI_PHY_MODE_11B: strcpy(i.phy, "b"); break;
                case WIFI_PHY_MODE_11G: strcpy(i.phy, "g"); break;
                case WIFI_PHY_MODE_HT20: strcpy(i.phy, "n"); break;
                case WIFI_PHY_MODE_HT40:
                    strcpy(i.phy, "n");
                    i.linkBw = 40;
                    break;
                case WIFI_PHY_MODE_HE20: strcpy(i.phy, "ax"); break;
                default: strcpy(i.phy, "?"); break;
            }
        }
        i.ip      = (uint32_t)WiFi.localIP();
        i.gateway = (uint32_t)WiFi.gatewayIP();
    }
    return i;
}

bool scanStart(const char *&err) {
    if (!wifi_setup::isConnected()) {  // never get in the way of a join
        err = "not connected";
        return false;
    }
    if (WiFi.scanComplete() == WIFI_SCAN_RUNNING) {
        err = "scan running";
        return false;
    }
    WiFi.scanDelete();
    if (WiFi.scanNetworks(true) != WIFI_SCAN_RUNNING) {
        err = "scan failed";
        return false;
    }
    return true;
}

int scanResult(Net *out, int max) {
    int n = WiFi.scanComplete();
    if (n == WIFI_SCAN_RUNNING) return -1;
    if (n < 0) return -2;
    int count = 0;
    for (int k = 0; k < n; k++) {  // keep the strongest `max`, strongest first
        Net x;
        strncpy(x.ssid, WiFi.SSID(k).c_str(), 32);
        x.ssid[32] = 0;
        x.rssi     = WiFi.RSSI(k);
        x.channel  = WiFi.channel(k);
        int at     = count;
        while (at > 0 && out[at - 1].rssi < x.rssi) at--;
        if (at >= max) continue;
        for (int j = min(count, max - 1); j > at; j--) out[j] = out[j - 1];
        out[at] = x;
        if (count < max) count++;
    }
    WiFi.scanDelete();
    return count;
}

bool ping(uint32_t ip, uint32_t timeoutMs, uint32_t &us, const char *&err) {
    if (!wifi_setup::isConnected()) {
        err = "not connected";
        return false;
    }
    if (!ip) ip = (uint32_t)WiFi.gatewayIP();
    int s = socket(AF_INET, SOCK_RAW, IP_PROTO_ICMP);
    if (s < 0) {
        err = "no socket";
        return false;
    }
    struct timeval tv = {(time_t)(timeoutMs / 1000), (suseconds_t)((timeoutMs % 1000) * 1000)};
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    static uint16_t seq = 0;
    constexpr uint16_t kId = 0x5A4B;
    uint8_t pkt[sizeof(icmp_echo_hdr) + 32];
    memset(pkt, 0, sizeof(pkt));
    auto *h = (icmp_echo_hdr *)pkt;
    ICMPH_TYPE_SET(h, ICMP_ECHO);
    ICMPH_CODE_SET(h, 0);
    h->id    = lwip_htons(kId);
    h->seqno = lwip_htons(++seq);
    for (size_t k = sizeof(icmp_echo_hdr); k < sizeof(pkt); k++) pkt[k] = (uint8_t)k;
    h->chksum = inet_chksum(pkt, sizeof(pkt));

    struct sockaddr_in to = {};
    to.sin_family      = AF_INET;
    to.sin_addr.s_addr = ip;
    int64_t t0         = esp_timer_get_time();
    bool ok            = false;
    err                = "timeout";
    if (sendto(s, pkt, sizeof(pkt), 0, (struct sockaddr *)&to, sizeof(to)) < 0) {
        err = "send failed";
    } else {
        uint8_t buf[96];
        while (elapsedUs(t0) < timeoutMs * 1000) {
            struct sockaddr_in from;
            socklen_t fromLen = sizeof(from);
            int len = recvfrom(s, buf, sizeof(buf), 0, (struct sockaddr *)&from, &fromLen);
            if (len <= 0) break;  // timed out
            auto *iph   = (struct ip_hdr *)buf;
            size_t hlen = IPH_HL(iph) * 4;
            if (len < (int)(hlen + sizeof(icmp_echo_hdr))) continue;
            auto *r = (icmp_echo_hdr *)(buf + hlen);
            if (ICMPH_TYPE(r) == ICMP_ER && r->id == h->id && r->seqno == h->seqno &&
                from.sin_addr.s_addr == ip) {
                us = elapsedUs(t0);
                ok = true;
                break;
            }
        }
    }
    close(s);
    return ok;
}

bool tcpConnect(const char *host, uint16_t port, uint32_t &dnsUs, uint32_t &tcpUs, const char *&err) {
    if (!wifi_setup::isConnected()) {
        err = "not connected";
        return false;
    }
    IPAddress ip;
    int64_t t0 = esp_timer_get_time();
    if (!WiFi.hostByName(host, ip)) {
        err = "dns failed";
        return false;
    }
    dnsUs = elapsedUs(t0);
    NetworkClient c;
    t0      = esp_timer_get_time();
    bool ok = c.connect(ip, port, 5000);
    tcpUs   = elapsedUs(t0);
    c.stop();
    if (!ok) err = "connect failed";
    return ok;
}

bool download(const char *url, uint32_t maxBytes, Download &out, const char *&err) {
    out = {};
    if (!wifi_setup::isConnected()) {
        err = "not connected";
        return false;
    }
    NetworkClientSecure secure;
    NetworkClient plain;
    HTTPClient http;
    secure.useBuiltinCACertBundle();
    // Bounds on the request before the body (HTTPClient has no overall
    // deadline): per hop 2 s to connect, 3 s for TLS, 2.5 s for a reply,
    // and at most 2 hops (github.com -> the asset host). Worst case about
    // 15 s; then the body loop stops kDownloadMs after the start.
    secure.setHandshakeTimeout(3);  // seconds; the default is 120
    http.setConnectTimeout(2000);
    http.setTimeout(2500);
    http.setFollowRedirects(HTTPC_FORCE_FOLLOW_REDIRECTS);
    http.setRedirectLimit(1);
    http.setUserAgent(String("cardputer-fw/") + FW_VERSION);
    bool https = strncmp(url, "https://", 8) == 0;
    if (!(https ? http.begin(secure, url) : http.begin(plain, url))) {
        err = "bad url";
        return false;
    }
    uint32_t t0 = millis();
    out.status  = http.GET();
    out.headMs  = millis() - t0;
    boot_guard::tick();
    if (out.status <= 0) {
        http.end();
        err = "request failed";
        return false;
    }
    NetworkClient *stream = http.getStreamPtr();
    int size              = http.getSize();  // -1 when not known
    uint32_t want         = size >= 0 && (uint32_t)size < maxBytes ? (uint32_t)size : maxBytes;
    static uint8_t buf[1024];
    uint32_t t1 = millis(), lastData = t1;
    while (out.bytes < want && http.connected() && millis() - t0 < kDownloadMs) {
        size_t avail = stream->available();
        if (!avail) {
            if (millis() - lastData > 3000) break;  // stalled
            delay(1);
            continue;
        }
        int n = stream->read(buf, min<size_t>(min<size_t>(avail, sizeof(buf)), want - out.bytes));
        if (n > 0) {
            out.bytes += n;
            lastData = millis();
        }
        boot_guard::tick();
    }
    out.bodyMs = millis() - t1;
    http.end();
    return true;
}

void restore() {
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.flush(d)) events::log("wifi_radio", d);  // the app's last settings
    if (s_dirty && wifi_setup::isOn()) {
        wifi_setup::off();  // the driver goes; the next start has the firmware's settings
        events::log("wifi_radio", "reset");
    }
    s_dirty   = false;
    s_started = false;  // the next app starts from a fresh baseline
}

void tick() {
    if (!s_log.pending()) return;
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.due(millis(), d)) events::log("wifi_radio", d);
}

}  // namespace wifi_lab
