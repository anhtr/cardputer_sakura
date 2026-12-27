// The microphone's settings as register bits, the readings worked out from its
// samples, and the clips' file format, with no hardware calls, so the host
// tests (tests/test_mic_logic.py) can run them. The hardware side is
// mic_lab.cpp (issue #53, ADR 0042).
//
// Register names and values: Everest ES8311 user guide rev 1.11.
#pragma once

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

namespace mic_logic {

// ---------------------------------------------------------------- settings ---

// Order = kKeyNames (what mic.set() takes).
enum Key { kGain, kScale, kVolume, kRate, kLowCut, kCut1, kCut2, kAuto, kAutoMax, kAutoMin, kAutoStep, kGate, kGateWait,
           kLowPower, kKeys };
constexpr const char *kKeyNames[] = {"gain",     "scale",    "volume",    "rate", "low_cut",   "cut1",      "cut2", "auto",
                                     "auto_max", "auto_min", "auto_step", "gate", "gate_wait", "low_power", nullptr};

struct Settings {
    int gain       = 24;     // the analog amplifier (PGA), dB: 0 to 30 in steps of 3
    int scale      = 24;     // ADC_SCALE, dB: 0 to 42 in steps of 6. 24 is the chip's default
    float volume   = 0;      // digital volume, dB: -95.5 to 32 in steps of 0.5
    int rate       = 16000;  // samples per second
    bool lowCut    = true;   // the high-pass filter
    int cut1       = 12;     // its two coefficients, as the chip has them, 0 to 31
    int cut2       = 10;
    bool autoGain  = false;  // the chip sets the level (ALC); `volume` is then the most it may add
    int autoMax    = 11;     // the loudest and quietest level it aims for: 0 to 15 (kLevelDb)
    int autoMin    = 7;
    int autoStep   = 5;      // a step of 0.25 dB every 2 << autoStep samples, 0 to 15
    int gate       = -1;     // the noise gate: -1 off, 0 to 15 (kGateDb)
    int gateWait   = 0;      // it closes after (gateWait + 1) * 2048 quiet samples, 0 to 15
    bool lowPower  = false;  // the low-power bits of the amplifier and the ADC
};

constexpr int kRates[] = {8000, 11025, 16000, 22050, 32000, 44100, 48000};
constexpr float kLevelDb[16] = {-30.1f, -24.1f, -20.6f, -18.1f, -16.1f, -14.5f, -13.2f, -12.0f,
                                -11.0f, -10.1f, -9.3f,  -8.5f,  -7.8f,  -7.2f,  -6.6f,  -6.0f};
constexpr int kGateDb[16] = {-96, -90, -84, -78, -72, -66, -60, -54, -51, -48, -45, -42, -39, -36, -33, -30};

inline bool wholeIn(double v, int lo, int hi, int step = 1) {
    return v >= lo && v <= hi && v == floor(v) && ((int)v - lo) % step == 0;
}

// False if the chip has no such value.
inline bool apply(Settings &s, Key k, double v) {
    switch (k) {
        case kGain:     if (!wholeIn(v, 0, 30, 3)) return false; s.gain = (int)v; return true;
        case kScale:    if (!wholeIn(v, 0, 42, 6)) return false; s.scale = (int)v; return true;
        case kVolume:   if (!(v >= -95.5 && v <= 32) || v * 2 != floor(v * 2)) return false; s.volume = (float)v; return true;
        case kRate:     for (int r : kRates) if (v == r) { s.rate = r; return true; } return false;
        case kLowCut:   s.lowCut = v != 0; return true;
        case kCut1:     if (!wholeIn(v, 0, 31)) return false; s.cut1 = (int)v; return true;
        case kCut2:     if (!wholeIn(v, 0, 31)) return false; s.cut2 = (int)v; return true;
        case kAuto:     s.autoGain = v != 0; return true;
        case kAutoMax:  if (!wholeIn(v, 0, 15)) return false; s.autoMax = (int)v; return true;
        case kAutoMin:  if (!wholeIn(v, 0, 15)) return false; s.autoMin = (int)v; return true;
        case kAutoStep: if (!wholeIn(v, 0, 15)) return false; s.autoStep = (int)v; return true;
        case kGate:     if (!wholeIn(v, -1, 15)) return false; s.gate = (int)v; return true;
        case kGateWait: if (!wholeIn(v, 0, 15)) return false; s.gateWait = (int)v; return true;
        case kLowPower: s.lowPower = v != 0; return true;
        default:        return false;
    }
}

// The registers the settings live in. The rest of the chip's setup is fixed (mic_lab.cpp).
constexpr uint8_t kRegLowPower = 0x0F, kRegInput = 0x14, kRegScale = 0x16, kRegVolume = 0x17, kRegAlc = 0x18,
                  kRegAlcLevel = 0x19, kRegGate = 0x1A, kRegHpf1 = 0x1B, kRegHpf2 = 0x1C;
struct RegValue { uint8_t reg, value; };
constexpr int kSettingRegs = 9;

inline void registers(const Settings &s, RegValue out[kSettingRegs]) {
    int i = 0;
    // LPPGA, LPPGAOUT, LPVCMMOD, LPADCVRP, LPFLASH, LPINT1: everything there but the DAC's.
    out[i++] = {kRegLowPower, (uint8_t)(s.lowPower ? 0x7B : 0x00)};
    out[i++] = {kRegInput, (uint8_t)(0x10 | (s.gain / 3))};  // MIC1P-MIC1N, no digital microphone
    out[i++] = {kRegScale, (uint8_t)(s.scale / 6)};
    out[i++] = {kRegVolume, (uint8_t)(0xBF + (int)(s.volume * 2))};
    out[i++] = {kRegAlc, (uint8_t)((s.autoGain ? 0x80 : 0) | (s.gate >= 0 ? 0x40 : 0) | s.autoStep)};
    out[i++] = {kRegAlcLevel, (uint8_t)((s.autoMax << 4) | s.autoMin)};
    out[i++] = {kRegGate, (uint8_t)((s.gateWait << 4) | (s.gate < 0 ? 0 : s.gate))};
    out[i++] = {kRegHpf1, (uint8_t)s.cut1};
    out[i++] = {kRegHpf2, (uint8_t)(0x40 | (s.lowCut ? 0x20 : 0) | s.cut2)};  // the equalizer stays bypassed
}

// The event log's text (39 characters at most).
inline void describe(char *d, size_t n, const Settings &s) {
    int len = snprintf(d, n, "%dHz %d/%d/%+.1fdB", s.rate, s.gain, s.scale, s.volume);
    auto add = [&](const char *t) {
        if (len > 0 && (size_t)len < n) len += snprintf(d + len, n - len, " %s", t);
    };
    if (!s.lowCut) add("nocut");
    if (s.autoGain) add("auto");
    if (s.gate >= 0) add("gate");
    if (s.lowPower) add("lp");
}

// --------------------------------------------------------------- readings ---

constexpr int kClipAt     = 32700;    // a sample this far out is counted as clipped
constexpr float kSilentDb = -127.5f;  // what a level of nothing reads

// False if every sample is the same: a data line that is stuck, high or low.
inline bool varies(const int16_t *x, int n) {
    for (int i = 1; i < n; i++)
        if (x[i] != x[0]) return true;
    return false;
}

inline float db(float power) { return power > 1.8e-13f ? 10.0f * log10f(power) : kSilentDb; }

// Levels over all samples since the last take(). 0 dBFS is a full-scale sine.
struct Meter {
    float sum = 0, sq = 0;
    uint32_t n = 0, clipped = 0;
    int lo = 32767, hi = -32768;

    void add(const int16_t *x, size_t count) {
        int64_t s = 0, q = 0;  // whole numbers per block: a float would drop the small samples
        for (size_t i = 0; i < count; i++) {
            int v = x[i];
            s += v;
            q += v * v;
            if (v < lo) lo = v;
            if (v > hi) hi = v;
            if (v >= kClipAt || v <= -kClipAt) clipped++;
        }
        sum += (float)s;
        sq += (float)q;
        n += count;
    }
    float offset() const { return n ? sum / n : 0; }
    // Without the constant offset, which is no sound.
    float rmsDb() const {
        if (!n) return kSilentDb;
        float m = offset(), var = sq / n - m * m;
        return db(var > 0 ? var * 2 / (32768.0f * 32768.0f) : 0);
    }
    float peakDb() const {
        if (!n) return kSilentDb;
        float p = (float)(hi > -lo ? hi : -lo) / 32768.0f;
        return db(p * p);
    }
    void clear() { *this = Meter(); }
};

// The spectrum of kFft samples: a real FFT done as a complex one of half the
// length, in place, with a Hann window. No tables: 512 sines a run are
// nothing at the ten or so a second an app asks for.
constexpr int kFft  = 1024;
constexpr int kBins = kFft / 2;

// `buf` holds kFft floats. On return buf[k] is the power at k * rate / kFft Hz,
// 1.0 for a full-scale sine there, for k below kBins.
inline void powerSpectrum(const int16_t *x, float *buf) {
    const float pi = 3.14159265358979f;
    float mean     = 0;
    for (int i = 0; i < kFft; i++) mean += x[i];
    mean /= kFft;
    for (int i = 0; i < kFft; i++) buf[i] = (x[i] - mean) / 32768.0f * (0.5f - 0.5f * cosf(2 * pi * i / kFft));
    const int n = kBins;  // complex points: buf[2i] + j buf[2i+1]
    for (int i = 1, j = 0; i < n; i++) {
        int bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            float a = buf[2 * i], b = buf[2 * i + 1];
            buf[2 * i] = buf[2 * j], buf[2 * i + 1] = buf[2 * j + 1];
            buf[2 * j] = a, buf[2 * j + 1] = b;
        }
    }
    for (int half = 1; half < n; half <<= 1) {
        for (int k = 0; k < half; k++) {
            float wr = cosf(pi * k / half), wi = -sinf(pi * k / half);
            for (int i = k; i < n; i += 2 * half) {
                float *p = buf + 2 * i, *q = buf + 2 * (i + half);
                float tr = q[0] * wr - q[1] * wi, ti = q[0] * wi + q[1] * wr;
                q[0] = p[0] - tr, q[1] = p[1] - ti;
                p[0] += tr, p[1] += ti;
            }
        }
    }
    // Untangle the two halves. Power k and n-k need the same two values, so work
    // from both ends and keep the results where their inputs were.
    const float scale = (4.0f / kFft) * (4.0f / kFft);
    float dc          = (buf[0] + buf[1]) * (buf[0] + buf[1]) * scale;
    for (int k = 1; k <= n / 2; k++) {
        int m    = n - k;
        float ar = buf[2 * k], ai = buf[2 * k + 1], br = buf[2 * m], bi = buf[2 * m + 1];
        float er = 0.5f * (ar + br), ei = 0.5f * (ai - bi);
        float gr = 0.5f * (ai + bi), gi = 0.5f * (br - ar);
        float c = cosf(pi * k / n), s = -sinf(pi * k / n);
        float tr = gr * c - gi * s, ti = gr * s + gi * c;
        buf[2 * k] = ((er + tr) * (er + tr) + (ei + ti) * (ei + ti)) * scale;
        buf[2 * m] = ((er - tr) * (er - tr) + (ti - ei) * (ti - ei)) * scale;
    }
    buf[0] = dc;
    for (int k = 1; k < n; k++) buf[k] = buf[2 * k];
}

// Power as the ear hears it (IEC 61672 A-weighting), as a factor on power.
inline float aWeight(float hz) {
    float f2 = hz * hz;
    float r  = 12194.0f * 12194.0f * f2 * f2 /
              ((f2 + 20.6f * 20.6f) * sqrtf((f2 + 107.7f * 107.7f) * (f2 + 737.9f * 737.9f)) * (f2 + 12194.0f * 12194.0f));
    return r * r * 1.5849f;  // +2.0 dB: 0 dB at 1 kHz
}

// How much quieter (or louder) A-weighting makes this spectrum, in dB.
inline float aCorrection(const float *power, int rate) {
    float all = 0, heard = 0;
    for (int k = 1; k < kBins; k++) {
        all += power[k];
        heard += power[k] * aWeight((float)k * rate / kFft);
    }
    return all > 0 && heard > 0 ? 10.0f * log10f(heard / all) : 0;
}

// The strongest frequency above `fromHz`, placed between bins by the shape of
// its peak. False when no frequency stands out: it has to be 12 dB above the
// average of the others, which noise all but never is.
inline bool strongest(const float *power, int rate, float fromHz, float &hz, float &level) {
    int from = (int)(fromHz * kFft / rate) + 1, best = from;
    for (int k = from; k < kBins - 1; k++)
        if (power[k] > power[best]) best = k;
    float rest = 0;
    for (int k = from; k < kBins; k++)
        if (k < best - 2 || k > best + 2) rest += power[k];
    level = db(power[best]);
    if (level < -110 || power[best] < 16 * rest / (kBins - from)) return false;
    float l = db(power[best - 1]), r = db(power[best + 1]), bend = l - 2 * level + r;
    float off = bend < -0.01f ? 0.5f * (l - r) / bend : 0;
    hz        = (best + (off > 0.5f ? 0.5f : off < -0.5f ? -0.5f : off)) * rate / kFft;
    return true;
}

// A level as one byte: 0 = -127.5 dBFS or less, 255 = 0 dBFS.
inline uint8_t dbByte(float d) {
    float v = (d + 127.5f) * 2 + 0.5f;
    return v <= 0 ? 0 : v >= 255 ? 255 : (uint8_t)v;
}
constexpr float byteDb(uint8_t b) { return b * 0.5f - 127.5f; }

// The loudest bin in each of `bands` equal parts of 0 to rate / 2.
inline void bands(const float *power, int count, uint8_t *out) {
    for (int b = 0; b < count; b++) {
        float p = 0;
        int k = b * kBins / count, end = (b + 1) * kBins / count;
        do p = power[k] > p ? power[k] : p;
        while (++k < end);
        out[b] = dbByte(db(p));
    }
}

// Where a picture of the wave should start so that it stands still: the first
// rise through the middle within the first `within` samples, or 0.
inline int trigger(const int16_t *x, int within, float mid) {
    for (int i = 1; i < within; i++)
        if (x[i - 1] < mid && x[i] >= mid) return i;
    return 0;
}

// ------------------------------------------------------------------ clips ---
// A clip is a WAV file (16 bit, mono) that any player opens. An extra chunk
// before the sound, which players skip, holds what the REC page shows. The
// header fills one SD card sector, so the sound is written sector by sector.

constexpr size_t kHeader     = 512;
constexpr uint32_t kMaxMs    = 10000;  // a recording stops here by itself
constexpr int kEnvelope      = 234;    // steps in 10 s, one byte each (dbByte)
constexpr size_t kChunkBytes = kHeader - 12 - 24 - 8 - 8;
constexpr uint8_t kVersion   = 1;

struct Clip {
    uint32_t rate  = 0;
    uint32_t bytes = 0;  // of sound
    int16_t gain   = 0;  // all gain settings together, in 0.1 dB
    bool autoGain  = false;
    uint8_t peak   = 0;  // dbByte
    uint32_t lost  = 0;  // blocks of 512 samples the SD card was too slow for
    uint8_t envelope[kEnvelope] = {};

    uint32_t ms() const { return rate ? (uint32_t)((uint64_t)bytes * 500 / rate) : 0; }
    int steps() const {
        int n = (int)((uint64_t)ms() * kEnvelope / kMaxMs) + 1;
        return n > kEnvelope ? kEnvelope : n;
    }
};

inline void put16(uint8_t *p, uint32_t v) { p[0] = v, p[1] = v >> 8; }
inline void put32(uint8_t *p, uint32_t v) { put16(p, v), put16(p + 2, v >> 16); }
inline uint32_t get16(const uint8_t *p) { return p[0] | p[1] << 8; }
inline uint32_t get32(const uint8_t *p) { return get16(p) | get16(p + 2) << 16; }

inline void writeHeader(const Clip &c, uint8_t h[kHeader]) {
    memset(h, 0, kHeader);
    memcpy(h, "RIFF", 4), put32(h + 4, kHeader - 8 + c.bytes), memcpy(h + 8, "WAVEfmt ", 8);
    put32(h + 16, 16), put16(h + 20, 1), put16(h + 22, 1), put32(h + 24, c.rate), put32(h + 28, c.rate * 2);
    put16(h + 32, 2), put16(h + 34, 16);
    uint8_t *m = h + 36;
    memcpy(m, "mlab", 4), put32(m + 4, kChunkBytes);
    m[8] = kVersion, m[9] = c.autoGain, m[10] = c.peak;
    put16(m + 12, (uint16_t)c.gain), put32(m + 16, c.lost);
    memcpy(m + 32, c.envelope, kEnvelope);
    memcpy(h + kHeader - 8, "data", 4), put32(h + kHeader - 4, c.bytes);
}

// False if this is not one of our clips. The length comes from the file's
// size: a recording cut short by a power loss never got its own written.
inline bool readHeader(const uint8_t h[kHeader], uint32_t fileSize, Clip &c) {
    const uint8_t *m = h + 36;
    if (fileSize < kHeader || memcmp(h, "RIFF", 4) || memcmp(h + 8, "WAVEfmt ", 8) || memcmp(m, "mlab", 4) ||
        get32(m + 4) != kChunkBytes || m[8] != kVersion || memcmp(h + kHeader - 8, "data", 4))
        return false;
    c.rate  = get32(h + 24);
    c.bytes = (fileSize - kHeader) & ~1u;
    if (c.rate < 8000 || c.rate > 48000) return false;
    c.autoGain = m[9], c.peak = m[10], c.gain = (int16_t)get16(m + 12), c.lost = get32(m + 16);
    memcpy(c.envelope, m + 32, kEnvelope);
    return true;
}

// Clip names are b<boot>_<number>.wav, so no two are ever the same. Nothing
// else in the folder is listed, played or erased.
inline bool parseName(const char *name, uint32_t &boot, uint32_t &number) {
    auto digits = [](const char *&p, uint32_t &v) {
        const char *start = p;
        for (v = 0; *p >= '0' && *p <= '9'; p++) {
            if (p - start >= 9) return false;
            v = v * 10 + (*p - '0');
        }
        return p > start;
    };
    if (*name++ != 'b' || !digits(name, boot) || *name++ != '_') return false;
    const char *n = name;
    return digits(name, number) && name - n >= 3 && !strcmp(name, ".wav");
}

inline void makeName(char *out, size_t n, uint32_t boot, uint32_t number) {
    snprintf(out, n, "b%lu_%03lu.wav", (unsigned long)boot, (unsigned long)number);
}

// Louder for playing back, without going past full scale.
inline int16_t boosted(int16_t v, float factor) {
    float f = v * factor;
    return f > 32767 ? 32767 : f < -32768 ? -32768 : (int16_t)f;
}

}  // namespace mic_logic
