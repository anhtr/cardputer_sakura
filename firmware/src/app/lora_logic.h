// The SX1262 LoRa radio's settings: what values it takes, how long a packet
// is on the air, where transmitting is allowed, and what its status bytes
// mean. No hardware calls, so the host tests (tests/test_lora_logic.py) can
// run it. ADR 0036.
//
// From the Semtech SX1261/2 datasheet (DS_SX1261-2_V2-2): spreading factor and
// bandwidth in section 6.1.1, time on air in 6.1.4.
#pragma once

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

namespace lora_logic {

struct Settings {
    float freq    = 915.0f;  // MHz
    float bw      = 125.0f;  // kHz
    int sf        = 9;       // 5..12
    int cr        = 5;       // 5..8, for 4/5 .. 4/8
    int sync      = 0x12;    // one byte: 0x12 private, 0x34 LoRaWAN, 0x2B Meshtastic
    int preamble  = 8;       // symbols
    bool crc      = true;
    bool iq       = false;   // inverted IQ (LoRaWAN downlinks)
    bool boost    = false;   // boosted receiver gain: hears more, draws more
    int ldro      = 2;       // low data rate optimization: 0 off, 1 on, 2 automatic
    int power     = -7;      // dBm at the chip, -9..22
    int ocp       = 140;     // over-current limit, mA
};

enum Key { kFreq, kBw, kSf, kCr, kSync, kPreamble, kCrc, kIq, kBoost, kLdro, kPower, kOcp, kKeys };
constexpr const char *kKeyNames[kKeys + 1] = {"freq", "bw",    "sf",   "cr",    "sync", "preamble", "crc",
                                              "iq",   "boost", "ldro", "power", "ocp",  nullptr};

constexpr float kBandwidths[10] = {7.8f, 10.4f, 15.6f, 20.8f, 31.25f, 41.7f, 62.5f, 125, 250, 500};

// What the chip can do (datasheet table 3-7: 150 to 960 MHz). Where it may
// transmit, and how loud, is txProblem().
inline bool valid(Key k, double v) {
    if (!(v == v)) return false;
    if (k == kFreq) return v >= 150 && v <= 960;
    if (k == kBw) {
        for (float b : kBandwidths)
            if (fabs(v - b) < 0.05) return true;
        return false;
    }
    if (v != floor(v)) return false;
    switch (k) {
        case kSf: return v >= 5 && v <= 12;
        case kCr: return v >= 5 && v <= 8;
        case kSync: return v >= 0 && v <= 255;
        case kPreamble: return v >= 6 && v <= 65535;
        case kCrc:
        case kIq:
        case kBoost: return v == 0 || v == 1;
        case kLdro: return v >= 0 && v <= 2;
        case kPower: return v >= -9 && v <= 22;
        case kOcp: return v >= 20 && v <= 140;
        default: return false;
    }
}

// Changes one setting; the caller checked valid().
inline void put(Settings &s, Key k, double v) {
    switch (k) {
        case kFreq: s.freq = (float)v; break;
        case kBw:
            // The exact bandwidth the chip gets, which txProblem() goes by.
            for (float b : kBandwidths)
                if (fabs(v - b) < 0.05) s.bw = b;
            break;
        case kSf: s.sf = (int)v; break;
        case kCr: s.cr = (int)v; break;
        case kSync: s.sync = (int)v; break;
        case kPreamble: s.preamble = (int)v; break;
        case kCrc: s.crc = v != 0; break;
        case kIq: s.iq = v != 0; break;
        case kBoost: s.boost = v != 0; break;
        case kLdro: s.ldro = (int)v; break;
        case kPower: s.power = (int)v; break;
        case kOcp: s.ocp = (int)v; break;
        default: break;
    }
}

// The longest to wait for the first signal reading after tuning, in us. The chip
// answers -127.5 dBm for the first few ms (measured by others at
// https://github.com/Meshcore-Portugal/lusofw/pull/32); that this takes longer
// at a narrow bandwidth is our assumption, so it allows 1000 periods of it. A
// channel that really is that quiet costs this long, hence the ends.
inline uint32_t settleMaxUs(float bwKhz) { return (uint32_t)fmin(20000.0, fmax(3000.0, 1e6 / bwKhz)); }

inline double symbolMs(const Settings &s) { return (double)(1UL << s.sf) / s.bw; }

// Automatic low data rate optimization: on from 16 ms a symbol, as RadioLib
// does it (the datasheet recommends it from 16.38 ms, section 6.1.1.4).
inline bool ldroOn(const Settings &s) { return s.ldro == 2 ? symbolMs(s) >= 16.0 : s.ldro == 1; }

// Time on air of a `len` byte packet with an explicit header, in ms
// (section 6.1.4).
inline double airMs(const Settings &s, int len) {
    bool low    = s.sf <= 6;  // SF5 and SF6 have two more symbols and a different header
    double bits = 8.0 * len + (s.crc ? 16 : 0) - 4.0 * s.sf + (low ? 0 : 8) + 20;
    if (bits < 0) bits = 0;
    int perSym  = 4 * (ldroOn(s) ? s.sf - 2 : s.sf);
    double syms = s.preamble + (low ? 6.25 : 4.25) + 8 + ceil(bits / perSym) * s.cr;
    return syms * symbolMs(s);
}

// What the US allows without a license in 902-928 MHz, on one channel with the
// cap's own 3 dBi antenna (ADR 0038). The firmware sends nothing else.
//
// - Where: the signal and its skirts stay in the band. The center keeps two
//   bandwidths from the edges, as LoRaWAN's lowest 500 kHz channel (903.0).
// - How loud, at 500 kHz: up to 1 W (47 CFR 15.247), which the chip can't reach.
// - How loud, below 500 kHz: 50 mV/m at 3 m (15.249), -4.2 dBm at the chip. The
//   chip's steps are typically accurate to 2 dB (datasheet table 3-9), so -7.
//   That is worked out, not measured on this cap.
constexpr float kTxLow = 902.0f, kTxHigh = 928.0f;
constexpr float kWideKhz  = 500;
constexpr int kNarrowDbm  = -7;

// Why these settings may not be sent with, or null if they may.
inline const char *txProblem(const Settings &s) {
    float keep = 2 * s.bw / 1000;
    if (s.freq < kTxLow + keep || s.freq > kTxHigh - keep) return "outside 902-928 MHz";
    if (s.bw < kWideKhz && s.power > kNarrowDbm) return "too much power";
    return nullptr;
}

// Whether the image rejection calibrated at `a` MHz still holds at `b`. The
// chip is calibrated for a whole ISM band at a time (datasheet section 9.2.1);
// elsewhere RadioLib does it again after 20 MHz.
inline bool sameCalibration(float a, float b) {
    constexpr float bands[5][2] = {{902, 928}, {863, 870}, {779, 787}, {470, 510}, {430, 440}};
    // A sweep starts and ends up to half a step outside the band.
    auto in = [](const float *band, float f) { return f >= band[0] - 0.5f && f <= band[1] + 0.5f; };
    for (auto &band : bands)
        if (in(band, a) || in(band, b)) return in(band, a) && in(band, b);
    return fabsf(a - b) < 20;
}

// The longest single transmission. It keeps a mistake (SF12 at 7.8 kHz is
// minutes for one packet) from holding the channel and the amplifier.
constexpr double kMaxAirMs = 5000;
constexpr int kMaxLen      = 255;

// GetPacketStatus in LoRa mode (section 13.5.3): RSSI of the packet, SNR, and
// the RSSI of the LoRa signal itself, which can be below the noise.
inline void packetStatus(const uint8_t b[3], float &rssi, float &snr, float &signal) {
    rssi   = -b[0] / 2.0f;
    snr    = (int8_t)b[1] / 4.0f;
    signal = -b[2] / 2.0f;
}

// GetStatus: bits 6..4 are the chip's mode (section 13.5.1).
inline const char *chipMode(uint8_t status) {
    switch ((status >> 4) & 7) {
        case 2: return "stdby_rc";
        case 3: return "stdby_xosc";
        case 4: return "fs";
        case 5: return "rx";
        case 6: return "tx";
        default: return "?";
    }
}

// The settings as one short text for the event log (at most 39 characters),
// e.g. "915.000 sf9 bw125 4/5 -5dBm".
inline void describe(char *out, size_t n, const Settings &s) {
    snprintf(out, n, "%.3f sf%d bw%g 4/%d %ddBm", (double)s.freq, s.sf, (double)s.bw, s.cr, s.power);
}

}  // namespace lora_logic
