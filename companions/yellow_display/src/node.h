// What a companion of ESP-NOW Lab does with the messages it gets, apart from
// any hardware, so that the host tests can run it (tests/test_espnowlab_app.py)
// and another board can use it. The other end is apps/espnowlab/link.lua.
//
// Every message starts with 8 bytes (numbers low byte first):
//   'E' 'L'  version  type  seq (2)  rate  flags
// rate: Espressif's code of the speed to answer at. flags: 1 = answer to
// everyone, so without the radio's own "got it" and retries.
//
//   Hello  'H'  channel (1)                    the lab is on this channel
//   Here   'h'  longest message (2), dBm, noise, kind (1)
//   Ping   'P'  filler
//   Pong   'p'  dBm, noise, rate it came at, 0, us until the answer (4), filler
//               up to the ping's length
//   Burst  'B'  number (2), filler             seq: which burst
//   Ask    'R'                                 how much of burst seq came in?
//   Report 'r'  messages (2), bytes (4), us from the first to the last (4), dBm
//   Text   'T'  up to 60 characters
//   Got    'g'                                 text seq is here
//   Press  'K'                                 the button here, seq times so far
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace lab {

constexpr uint8_t kVersion    = 1;
constexpr size_t kHeader      = 8;
constexpr size_t kMaxText     = 60;
constexpr uint8_t kAnswerAll  = 1;
constexpr uint8_t kKindYellow = 1;  // a yellow display
constexpr int kChannels       = 11;
constexpr uint32_t kLostMs    = 10000;  // nothing from the lab for this long: look for it
constexpr uint32_t kDwellMs   = 450;    // on each channel; the lab says hello every 200 ms while it looks

struct Rx {
    uint8_t from[6];
    int8_t rssi, noise;
    uint8_t rate;  // the code it came at
    uint32_t us;   // when
    const uint8_t *data;
    size_t len;
};

// The radio, as the node needs it.
class Radio {
public:
    virtual ~Radio() {}
    virtual void send(const uint8_t *to, const uint8_t *data, size_t len, uint8_t rate) = 0;  // to null: everyone
    virtual void setChannel(int channel) = 0;
    virtual uint32_t micros() = 0;
    virtual size_t longest() = 0;
};

inline void put16(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v, p[1] = (uint8_t)(v >> 8); }
inline void put32(uint8_t *p, uint32_t v) { put16(p, v), put16(p + 2, v >> 16); }
inline uint16_t get16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }

class Node {
public:
    // For the screen.
    int channel = 1;
    bool linked = false;
    int8_t rssi = 0;
    uint32_t pings = 0, received = 0, presses = 0;
    uint32_t burstCount = 0, burstBytes = 0, burstUs = 0;  // the last burst
    uint32_t texts = 0;                                    // goes up with each new text
    char text[kMaxText + 1] = "";

    explicit Node(Radio &r) : radio_(r) {}

    void begin(uint32_t nowMs) {
        since_ = nowMs;
        radio_.setChannel(channel);
    }

    // Often: looks on the next channel while the lab is not there.
    void tick(uint32_t nowMs) {
        if (linked && nowMs - since_ > kLostMs) {
            linked = false;
            since_ = nowMs;  // first a while longer on this one
        } else if (!linked && nowMs - since_ > kDwellMs) {
            since_  = nowMs;
            channel = channel % kChannels + 1;
            radio_.setChannel(channel);
        }
    }

    // One message from the air. Anything that isn't ESP-NOW Lab's is ignored.
    void receive(const Rx &m, uint32_t nowMs) {
        const uint8_t *d = m.data;
        if (m.len < kHeader || d[0] != 'E' || d[1] != 'L' || d[2] != kVersion) return;
        const uint8_t type = d[3];
        const uint16_t seq = get16(d + 4);
        if (type == 'H') {
            // A loud neighbor channel can be heard too, so the lab says which it is on.
            if (m.len < kHeader + 1 || d[8] < 1 || d[8] > kChannels) return;
            if (d[8] != channel) {
                channel = d[8];
                radio_.setChannel(channel);
            }
        } else if (!strchr("PBRT", type)) {
            return;
        }
        if (type != 'H' && !linked) return;  // maybe from a neighbor channel: wait for the hello
        linked = true;
        since_ = nowMs;
        received++;
        rssi = m.rssi;
        memcpy(owner_, m.from, 6);
        switch (type) {
            case 'H': {
                uint8_t b[5] = {0, 0, (uint8_t)m.rssi, (uint8_t)m.noise, kKindYellow};
                put16(b, (uint32_t)radio_.longest());
                answer(m, 'h', b, sizeof(b), 0);
                break;
            }
            case 'P': {
                pings++;
                uint8_t b[8] = {(uint8_t)m.rssi, (uint8_t)m.noise, m.rate, 0};
                put32(b + 4, radio_.micros() - m.us);
                answer(m, 'p', b, sizeof(b), m.len);
                break;
            }
            case 'B': {
                if (m.len < kHeader + 2) return;
                uint16_t n = get16(d + 8);
                if (seq != burst_ || !burstCount) {
                    burst_     = seq;
                    burstCount = burstBytes = burstUs = 0;
                    rssiSum_   = 0;
                    firstUs_   = m.us;
                } else if (n <= lastN_) {
                    return;  // the same one again: our "got it" was lost
                }
                lastN_ = n;
                burstCount++;
                burstBytes += (uint32_t)m.len;
                burstUs = m.us - firstUs_;
                rssiSum_ += m.rssi;
                break;
            }
            case 'R': {
                uint8_t b[11] = {};
                if (seq == burst_ && burstCount) {
                    put16(b, burstCount);
                    put32(b + 2, burstBytes);
                    put32(b + 6, burstUs);
                    b[10] = (uint8_t)(rssiSum_ / (int32_t)burstCount);
                }
                answer(m, 'r', b, sizeof(b), 0);
                break;
            }
            case 'T': {
                answer(m, 'g', nullptr, 0, 0);
                if (texts && seq == lastText_) return;  // sent again: our answer was lost
                lastText_ = seq;
                size_t n  = m.len - kHeader < kMaxText ? m.len - kHeader : kMaxText;
                for (size_t k = 0; k < n; k++) text[k] = d[kHeader + k] >= 32 && d[kHeader + k] < 127 ? (char)d[kHeader + k] : '?';
                text[n] = 0;
                texts++;
                break;
            }
        }
    }

    // The button here was pressed.
    void press() {
        presses++;
        if (!linked) return;
        uint8_t out[kHeader];
        header(out, 'K', (uint16_t)presses, 0, 0);
        radio_.send(owner_, out, sizeof(out), 0);
    }

private:
    static void header(uint8_t *out, uint8_t type, uint16_t seq, uint8_t rate, uint8_t flags) {
        out[0] = 'E', out[1] = 'L', out[2] = kVersion, out[3] = type;
        put16(out + 4, seq);
        out[6] = rate, out[7] = flags;
    }

    // Answers with `body`, with filler up to `size` bytes in all.
    void answer(const Rx &m, uint8_t type, const uint8_t *body, size_t n, size_t size) {
        static uint8_t out[1470];
        size_t len = kHeader + n;
        header(out, type, get16(m.data + 4), m.data[6], m.data[7]);
        if (n) memcpy(out + kHeader, body, n);
        if (size > radio_.longest()) size = radio_.longest();
        if (size > sizeof(out)) size = sizeof(out);
        for (; len < size; len++) out[len] = (uint8_t)len;
        radio_.send(m.data[7] & kAnswerAll ? nullptr : m.from, out, len, m.data[6]);
    }

    Radio &radio_;
    uint32_t since_ = 0, firstUs_ = 0;
    uint8_t owner_[6] = {};
    uint16_t burst_ = 0, lastN_ = 0, lastText_ = 0;
    int32_t rssiSum_ = 0;
};

}  // namespace lab
