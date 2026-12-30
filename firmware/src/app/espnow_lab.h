// ESP-NOW for apps (apps/espnowlab, ADR 0052): short messages straight from one
// Espressif chip to another over the Wi-Fi radio, with no router.
//
// It has the radio to itself: start() leaves the network, and the radio stays
// on without one (wifi_setup::startAlone()), so the app picks the channel and
// nothing scans or joins meanwhile. restore() (from api::cleanup()) turns the
// radio off, and net_policy::afterApp() starts it again as the home screen
// wants. The transmit power is wifi_lab::setTxPower()'s.
//
// Messages are not encrypted: anyone near with such a chip can read them.
#pragma once
#include "espnow_logic.h"

namespace espnow_lab {

constexpr int kMaxBurstMs = 3000;
constexpr int kMaxHead    = 32;  // bytes the app puts in front of a burst's messages

// Each returns false with `err` and changes nothing.
bool start(int channel, const char *&err);
bool setChannel(int channel, const char *&err);
void stop();  // the radio goes off
bool isOn();

// Queues one message of 1 to kMaxData bytes and returns at once. `to` null:
// everyone. A message to one device is sent again by the radio until that
// device says it has it (status().acked); one to everyone goes out once.
// `rate`: a place in espnow_logic::kRates. `us`: when it was queued (esp_timer).
bool send(const uint8_t *to, const uint8_t *data, size_t len, int rate, uint32_t &us, const char *&err);

// The oldest message not taken yet: its length, or -1. Then take() it.
int waiting();
bool take(espnow_logic::Meta &m, uint8_t *data);

// Sends messages of `bytes` bytes one after the other for `ms`, in the
// background: `head`, the message's number (2 bytes) and filler.
bool burst(const uint8_t *to, const uint8_t *head, size_t headLen, size_t bytes, int ms, int rate, const char *&err);

struct Status {
    bool on, bursting;
    int channel;
    int version;              // of ESP-NOW: 1 or 2
    uint8_t addr[espnow_logic::kAddr];
    // Since start(). `acked`: sent, and for one device also answered by its
    // radio. `failed`: given up. `dropped`: came in while the inbox was full.
    uint32_t sent, acked, failed, received, dropped;
    uint32_t burstSent, burstAcked, burstUs;  // the last burst, or so far
};
Status status();

void tick();     // from api::tick()
void restore();  // from api::cleanup()

}  // namespace espnow_lab
