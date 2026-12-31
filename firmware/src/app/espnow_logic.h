// The parts of ESP-NOW for apps (espnow_lab.*, ADR 0052) that need no radio:
// the speeds, the addresses, and the messages that wait for the app. Tested on
// the host (tests/test_espnow_logic.py).
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace espnow_logic {

constexpr int kMinChannel = 1, kMaxChannel = 11;  // what the US allows, and the driver's default
constexpr size_t kMaxData  = 1470;  // ESP_NOW_MAX_DATA_LEN_V2
constexpr size_t kInboxCap = 4096;  // bytes, for the messages that wait
constexpr int kAddr        = 6;

// ---------------------------------------------------------------- speeds ---
// `code` is Espressif's wifi_phy_rate_t, and what the receiver reports.
enum class Kind : uint8_t { B, G, N };
struct Rate {
    const char *name;  // Mbit/s, as apps write it
    uint8_t code;
    Kind kind;
};
constexpr Rate kRates[] = {
    {"1", 0x00, Kind::B},    {"2", 0x01, Kind::B},   {"5.5", 0x02, Kind::B}, {"11", 0x03, Kind::B},
    {"6", 0x0B, Kind::G},    {"9", 0x0F, Kind::G},   {"12", 0x0A, Kind::G},  {"18", 0x0E, Kind::G},
    {"24", 0x09, Kind::G},   {"36", 0x0D, Kind::G},  {"48", 0x08, Kind::G},  {"54", 0x0C, Kind::G},
    {"6.5n", 0x10, Kind::N}, {"13n", 0x11, Kind::N}, {"19.5n", 0x12, Kind::N}, {"26n", 0x13, Kind::N},
    {"39n", 0x14, Kind::N},  {"52n", 0x15, Kind::N}, {"58.5n", 0x16, Kind::N}, {"65n", 0x17, Kind::N},
};
constexpr int kRateCount = sizeof(kRates) / sizeof(kRates[0]);

inline int rateByName(const char *name) {
    for (int k = 0; k < kRateCount; k++)
        if (!strcmp(kRates[k].name, name)) return k;
    return -1;
}
// The speed of a received message. sigMode 0: an 802.11b/g message, 1: 802.11n.
// The short-preamble codes 5 to 7 are the same speeds as 1 to 3.
inline int rateOfReceived(int sigMode, int rate, int mcs) {
    int code = sigMode ? 0x10 + mcs : rate >= 5 && rate <= 7 ? rate - 4 : rate;
    for (int k = 0; k < kRateCount; k++)
        if (kRates[k].code == code) return k;
    return -1;
}

// ------------------------------------------------------------- addresses ---
// "A0:B1:C2:D3:E4:F5", either case. False if it is anything else.
inline bool parseAddr(const char *s, uint8_t out[kAddr]) {
    auto digit = [](char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'A' && c <= 'F' ? c - 'A' + 10 : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1; };
    for (int k = 0; k < kAddr; k++) {
        int hi = digit(s[0]);
        if (hi < 0) return false;
        int lo = digit(s[1]);
        if (lo < 0 || s[2] != (k < kAddr - 1 ? ':' : 0)) return false;
        out[k] = (uint8_t)(hi << 4 | lo);
        s += 3;
    }
    return true;
}
inline void formatAddr(const uint8_t a[kAddr], char out[18]) {
    const char *hex = "0123456789ABCDEF";
    for (int k = 0; k < kAddr; k++) {
        out[k * 3]     = hex[a[k] >> 4];
        out[k * 3 + 1] = hex[a[k] & 15];
        out[k * 3 + 2] = k < kAddr - 1 ? ':' : 0;
    }
}

// ----------------------------------------------------------------- inbox ---
struct Meta {
    uint8_t from[kAddr];
    bool toAll;           // sent to everyone, not to this device
    int8_t rssi, noise;   // dBm
    int8_t rate;          // place in kRates, -1 unknown
    uint8_t channel;
    uint32_t us;          // when it came in (esp_timer)
    uint16_t len;
};

// Messages in the order they came, of any length, in one block of memory. When
// a new one doesn't fit it is left out: the app is behind, and what waits is
// older but whole. Not safe between tasks by itself.
class Inbox {
public:
    void use(uint8_t *mem, size_t cap) {
        mem_ = mem;
        cap_ = cap;
        head_ = used_ = 0;
    }
    bool push(const Meta &m, const uint8_t *data) {
        size_t need = sizeof(Meta) + m.len;
        if (!mem_ || m.len > kMaxData || used_ + need > cap_) return false;
        put(&m, sizeof(m));
        put(data, m.len);
        return true;
    }
    // The oldest message's length, or -1.
    int next() const {
        if (!used_) return -1;
        Meta m;
        get(&m, sizeof(m), 0);
        return m.len;
    }
    // Takes the oldest message out. `data` has room for next() bytes.
    bool pop(Meta &m, uint8_t *data) {
        if (!used_) return false;
        get(&m, sizeof(m), 0);
        get(data, m.len, sizeof(m));
        size_t took = sizeof(m) + m.len;
        head_       = (head_ + took) % cap_;
        used_ -= took;
        return true;
    }

private:
    void put(const void *p, size_t n) {
        size_t at = (head_ + used_) % cap_, first = n < cap_ - at ? n : cap_ - at;
        memcpy(mem_ + at, p, first);
        memcpy(mem_, (const uint8_t *)p + first, n - first);
        used_ += n;
    }
    void get(void *p, size_t n, size_t skip) const {
        size_t at = (head_ + skip) % cap_, first = n < cap_ - at ? n : cap_ - at;
        memcpy(p, mem_ + at, first);
        memcpy((uint8_t *)p + first, mem_, n - first);
    }
    uint8_t *mem_ = nullptr;
    size_t cap_ = 0, head_ = 0, used_ = 0;
};

// ----------------------------------------------------------------- burst ---
// One message of a burst: the app's head, the message's number (2 bytes, low
// one first), and filler up to `bytes`.
inline void fillBurst(uint8_t *out, size_t bytes, const uint8_t *head, size_t headLen) {
    memcpy(out, head, headLen);
    for (size_t k = headLen; k < bytes; k++) out[k] = (uint8_t)k;
}
inline void numberBurst(uint8_t *msg, size_t headLen, uint16_t n) {
    msg[headLen]     = (uint8_t)n;
    msg[headLen + 1] = (uint8_t)(n >> 8);
}

}  // namespace espnow_logic
