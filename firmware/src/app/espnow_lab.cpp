#include "espnow_lab.h"

#include <Arduino.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_timer.h>
#include <esp_wifi.h>
#include <freertos/FreeRTOS.h>
#include <freertos/semphr.h>
#include <freertos/task.h>

#include <new>

#include "../system/wifi_setup.h"
#include "cpu_lab.h"
#include "events.h"

namespace espnow_lab {

using namespace espnow_logic;

namespace {

constexpr uint32_t kWifiMinMhz  = 80;         // ADR 0033
constexpr size_t kMinFreeAfter  = 24 * 1024;  // with the radio on: its buffers grow under traffic
constexpr int kMaxInFlight      = 4;          // messages handed to the driver and not yet reported
constexpr uint32_t kSentWaitMs  = 250;        // a message that is sent again and again takes tens of ms
constexpr uint32_t kReportMs    = 1000;       // no report after this long: it won't come
constexpr uint8_t kEveryone[kAddr] = {255, 255, 255, 255, 255, 255};

bool s_on     = false;
int s_channel = 0;
uint32_t s_version = 1;
wifi_ps_type_t s_sleepBefore = WIFI_PS_MIN_MODEM;

SemaphoreHandle_t s_lock = nullptr;  // the inbox: filled by the Wi-Fi task, emptied by the app
SemaphoreHandle_t s_sent = nullptr;  // given each time the driver reports a message
uint8_t *s_mem = nullptr;
Inbox s_inbox;

// Written by the Wi-Fi task, and s_sentCount also by the app and the burst.
volatile uint32_t s_acked = 0, s_failed = 0, s_received = 0, s_dropped = 0;
volatile uint32_t s_sentCount = 0;
uint32_t s_lastSentMs    = 0;
volatile bool s_bursting = false;

// The driver keeps a list of the devices it sends to, and a speed for each.
struct Peer {
    uint8_t addr[kAddr];
    int8_t rate;  // -1: this place is free
    uint32_t used;
};
constexpr int kPeers = 8;
Peer s_peers[kPeers];
uint32_t s_uses = 0;

struct Burst {
    uint8_t to[kAddr];
    size_t bytes, headLen;
    uint32_t ms;
    uint8_t msg[kMaxData];
};
Burst *s_burst = nullptr;
volatile bool s_burstStop = false;
volatile uint32_t s_burstSent = 0, s_burstAcked = 0, s_burstUs = 0;

// Messages the driver has not reported yet. One it forgot must not leave the
// app "busy" for good.
uint32_t inFlight() {
    uint32_t n = s_sentCount - s_acked - s_failed;
    if (n && !s_bursting && millis() - s_lastSentMs > kReportMs) {
        s_failed = s_failed + n;
        n        = 0;
    }
    return n;
}

void onReceive(const esp_now_recv_info_t *info, const uint8_t *data, int len) {
    Meta m;
    m.us = (uint32_t)esp_timer_get_time();
    if (len < 1 || len > (int)kMaxData) return;
    memcpy(m.from, info->src_addr, kAddr);
    m.toAll   = memcmp(info->des_addr, kEveryone, kAddr) == 0;
    m.rssi    = (int8_t)info->rx_ctrl->rssi;
    m.noise   = (int8_t)info->rx_ctrl->noise_floor;
    m.rate    = (int8_t)rateOfReceived(info->rx_ctrl->sig_mode, info->rx_ctrl->rate, info->rx_ctrl->mcs);
    m.channel = (uint8_t)info->rx_ctrl->channel;
    m.len     = (uint16_t)len;
    s_received = s_received + 1;
    xSemaphoreTake(s_lock, portMAX_DELAY);
    bool ok = s_inbox.push(m, data);
    xSemaphoreGive(s_lock);
    if (!ok) s_dropped = s_dropped + 1;
}

void onSent(const esp_now_send_info_t *, esp_now_send_status_t status) {
    bool ok = status == ESP_NOW_SEND_SUCCESS;
    if (ok) s_acked = s_acked + 1;
    else s_failed = s_failed + 1;
    if (ok && s_bursting) s_burstAcked = s_burstAcked + 1;
    xSemaphoreGive(s_sent);
}

const char *errorText(esp_err_t rc) {
    switch (rc) {
        case ESP_ERR_ESPNOW_NO_MEM: return "not enough memory";
        case ESP_ERR_ESPNOW_CHAN: return "wrong channel";
        case ESP_ERR_ESPNOW_NOT_INIT: return "not started";
        default: return esp_err_to_name(rc);
    }
}

// Makes sure the driver knows `to` and sends to it at `rate`.
bool usePeer(const uint8_t *to, int rate, const char *&err) {
    Peer *p = nullptr, *oldest = &s_peers[0];
    for (Peer &x : s_peers) {
        if (x.rate >= 0 && !memcmp(x.addr, to, kAddr)) p = &x;
        if (x.rate < 0) x.used = 0;
        if (x.used < oldest->used) oldest = &x;
    }
    if (p && p->rate == rate) {
        p->used = ++s_uses;
        return true;
    }
    // A message on its way must not change speed or lose its peer.
    if (inFlight()) {
        err = "busy";
        return false;
    }
    if (!p) {
        p = oldest;
        if (p->rate >= 0) esp_now_del_peer(p->addr);
        p->rate = -1;
        esp_now_peer_info_t info = {};
        memcpy(info.peer_addr, to, kAddr);
        info.channel = 0;  // the one the radio is on
        info.ifidx   = WIFI_IF_STA;
        esp_err_t rc = esp_now_add_peer(&info);
        if (rc != ESP_OK && rc != ESP_ERR_ESPNOW_EXIST) {
            err = errorText(rc);
            return false;
        }
        memcpy(p->addr, to, kAddr);
        p->rate = 0;  // the driver's own default: 1 Mbit/s
    }
    const Rate &r = kRates[rate];
    esp_now_rate_config_t cfg = {};
    cfg.phymode = r.kind == Kind::B ? WIFI_PHY_MODE_11B : r.kind == Kind::G ? WIFI_PHY_MODE_11G : WIFI_PHY_MODE_HT20;
    cfg.rate    = (wifi_phy_rate_t)r.code;
    esp_err_t rc = esp_now_set_peer_rate_config(p->addr, &cfg);
    if (rc != ESP_OK) {
        err = errorText(rc);
        return false;
    }
    p->rate = (int8_t)rate;
    p->used = ++s_uses;
    return true;
}

// Counted before it goes, because the report can come before esp_now_send()
// returns.
esp_err_t handOver(const uint8_t *to, const uint8_t *data, size_t len) {
    s_lastSentMs = millis();
    s_sentCount  = s_sentCount + 1;
    esp_err_t rc = esp_now_send(to, data, len);
    if (rc != ESP_OK) s_sentCount = s_sentCount - 1;
    return rc;
}

// Sends the next message when the driver reports the one before, as Espressif
// advises, and from a task of its own: the app only runs 30 times a second.
void burstTask(void *) {
    Burst &b    = *s_burst;
    int64_t t0  = esp_timer_get_time();
    uint16_t n  = 0;
    while (!s_burstStop && esp_timer_get_time() - t0 < (int64_t)b.ms * 1000) {
        numberBurst(b.msg, b.headLen, n);
        xSemaphoreTake(s_sent, 0);  // an old report
        esp_err_t rc = handOver(b.to, b.msg, b.bytes);
        if (rc != ESP_OK) {
            vTaskDelay(1);  // no buffer free right now
            continue;
        }
        n++;
        s_burstSent = s_burstSent + 1;
        xSemaphoreTake(s_sent, pdMS_TO_TICKS(kSentWaitMs));
    }
    s_burstUs = (uint32_t)(esp_timer_get_time() - t0);
    delete s_burst;
    s_burst    = nullptr;
    s_bursting = false;
    vTaskDelete(nullptr);
}

void endBurst() {
    s_burstStop = true;
    for (int k = 0; s_bursting && k < 600; k++) delay(1);
    s_burstStop = false;
}

void freeAll() {
    if (s_lock) vSemaphoreDelete(s_lock);
    if (s_sent) vSemaphoreDelete(s_sent);
    free(s_mem);
    s_lock = s_sent = nullptr;
    s_mem  = nullptr;
    s_inbox.use(nullptr, 0);
}

}  // namespace

bool isOn() { return s_on; }

bool start(int channel, const char *&err) {
    if (s_on) return setChannel(channel, err);
    if (channel < kMinChannel || channel > kMaxChannel) {
        err = "out of range";
        return false;
    }
    if (cpu_lab::freqMhz() < kWifiMinMhz) {
        err = "cpu below 80 MHz";
        return false;
    }
    s_lock = xSemaphoreCreateMutex();
    s_sent = xSemaphoreCreateBinary();
    s_mem  = (uint8_t *)malloc(kInboxCap);
    if (!s_lock || !s_sent || !s_mem) {
        freeAll();
        err = "not enough memory";
        return false;
    }
    s_inbox.use(s_mem, kInboxCap);
    for (Peer &p : s_peers) p.rate = -1;
    s_sentCount = s_acked = s_failed = s_received = s_dropped = 0;
    s_burstSent = s_burstAcked = s_burstUs = 0;

    // The receiver has to stay on. Arduino sets the power save mode by itself
    // when the radio comes on, so it is told before.
    wifi_setup::off();
    s_sleepBefore = WiFi.getSleep();
    WiFi.setSleep(WIFI_PS_NONE);
    err  = "the radio did not start";
    s_on = true;  // from here on stop() cleans up
    if (!wifi_setup::startAlone() || esp_wifi_set_channel((uint8_t)channel, WIFI_SECOND_CHAN_NONE) != ESP_OK ||
        esp_now_init() != ESP_OK) {
        stop();
        return false;
    }
    if (ESP.getFreeHeap() < kMinFreeAfter) {
        stop();
        err = "not enough memory";
        return false;
    }
    esp_now_register_recv_cb(onReceive);
    esp_now_register_send_cb(onSent);
    if (esp_now_get_version(&s_version) != ESP_OK) s_version = 1;
    s_channel = channel;
    char d[16];
    snprintf(d, sizeof(d), "on, channel %d", channel);
    events::log("espnow", d);
    return true;
}

bool setChannel(int channel, const char *&err) {
    if (!s_on) {
        err = "not started";
        return false;
    }
    if (channel < kMinChannel || channel > kMaxChannel) {
        err = "out of range";
        return false;
    }
    if (s_bursting || inFlight()) {
        err = "busy";
        return false;
    }
    esp_err_t rc = esp_wifi_set_channel((uint8_t)channel, WIFI_SECOND_CHAN_NONE);
    if (rc != ESP_OK) {
        err = errorText(rc);
        return false;
    }
    s_channel = channel;
    return true;
}

void stop() {
    if (!s_on) return;
    endBurst();
    esp_now_unregister_recv_cb();
    esp_now_unregister_send_cb();
    esp_now_deinit();
    wifi_setup::off();
    WiFi.setSleep(s_sleepBefore);
    s_on = false;
    freeAll();
    events::log("espnow", "off");
}

bool send(const uint8_t *to, const uint8_t *data, size_t len, int rate, uint32_t &us, const char *&err) {
    if (!s_on) {
        err = "not started";
        return false;
    }
    if (s_bursting || inFlight() >= kMaxInFlight) {
        err = "busy";
        return false;
    }
    if (len > ESP_NOW_MAX_DATA_LEN && s_version < 2) {
        err = "too long";
        return false;
    }
    if (!to) to = kEveryone;
    if (!usePeer(to, rate, err)) return false;
    us           = (uint32_t)esp_timer_get_time();
    esp_err_t rc = handOver(to, data, len);
    if (rc != ESP_OK) err = errorText(rc);
    return rc == ESP_OK;
}

int waiting() {
    if (!s_on) return -1;
    xSemaphoreTake(s_lock, portMAX_DELAY);
    int n = s_inbox.next();
    xSemaphoreGive(s_lock);
    return n;
}

bool take(Meta &m, uint8_t *data) {
    if (!s_on) return false;
    xSemaphoreTake(s_lock, portMAX_DELAY);
    bool ok = s_inbox.pop(m, data);
    xSemaphoreGive(s_lock);
    return ok;
}

bool burst(const uint8_t *to, const uint8_t *head, size_t headLen, size_t bytes, int ms, int rate, const char *&err) {
    if (!s_on) {
        err = "not started";
        return false;
    }
    if (s_bursting || inFlight()) {
        err = "busy";
        return false;
    }
    if (bytes > ESP_NOW_MAX_DATA_LEN && s_version < 2) {
        err = "too long";
        return false;
    }
    if (!to) to = kEveryone;
    if (!usePeer(to, rate, err)) return false;
    s_burst = new (std::nothrow) Burst;
    if (!s_burst) {
        err = "not enough memory";
        return false;
    }
    memcpy(s_burst->to, to, kAddr);
    s_burst->bytes   = bytes;
    s_burst->headLen = headLen;
    s_burst->ms      = (uint32_t)ms;
    fillBurst(s_burst->msg, bytes, head, headLen);
    s_burstSent = s_burstAcked = s_burstUs = 0;
    s_burstStop = false;
    s_bursting  = true;
    // On the Wi-Fi task's core and below it, so the app and the keys go on.
    if (xTaskCreatePinnedToCore(burstTask, "espnow_burst", 3072, nullptr, 5, nullptr, 0) != pdPASS) {
        delete s_burst;
        s_burst    = nullptr;
        s_bursting = false;
        err        = "not enough memory";
        return false;
    }
    return true;
}

Status status() {
    Status s{};
    s.on = s_on;
    if (!s_on) return s;
    s.bursting   = s_bursting;
    s.channel    = s_channel;
    s.version    = (int)s_version;
    s.sent       = s_sentCount;
    s.acked      = s_acked;
    s.failed     = s_failed;
    s.received   = s_received;
    s.dropped    = s_dropped;
    s.burstSent  = s_burstSent;
    s.burstAcked = s_burstAcked;
    s.burstUs    = s_burstUs;
    esp_wifi_get_mac(WIFI_IF_STA, s.addr);
    return s;
}

void tick() {
    if (s_on && !wifi_setup::isOn()) stop();  // something else turned the radio off
}

void restore() { stop(); }

}  // namespace espnow_lab
