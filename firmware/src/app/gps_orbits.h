// GPS orbit data for the receiver (ADR 0040): reads NOAA's public file of what
// the GPS satellites broadcast, keeps the newest set per satellite, and packs
// it the way the receiver takes it. No hardware calls, so the host tests
// (tests/test_gps_orbits.py) can run it.
//
// The file: RINEX 2.11 navigation data, gzipped, one per UTC day, rebuilt every
// hour. The messages: MSG-GPSEPH and AID-INI in chapter 3 of the receiver's
// protocol specification V6.3.2 (linked in ADR 0039). GPS only.
#pragma once

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

namespace gps_orbits {

// ------------------------------------------------------------------- time ---

// GPS time has no leap seconds: 18 s ahead of UTC since 2017. A second off
// would not matter here.
constexpr uint32_t kEpoch = 315964800;  // January 6, 1980, in Unix time
constexpr uint32_t kLeap  = 18;
constexpr uint32_t kWeek  = 604800;

inline uint32_t gpsTime(time_t utc) { return (uint32_t)(utc - kEpoch) + kLeap; }

// Days from 1970 to a date (proleptic Gregorian).
inline int32_t daysTo(int y, int m, int d) {
    y -= m <= 2;
    int32_t era = y / 400;
    int32_t yoe = y - era * 400, doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    return era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
}

// A satellite sends one set for 2 hours, good for 2 hours either side of its
// reference time. Older ones still say well enough where the satellite is.
constexpr uint32_t kUsableS  = 4 * 3600;
constexpr uint32_t kRefreshS = 55 * 60;  // the file changes every hour

inline bool usable(uint32_t toe, uint32_t now) {
    uint32_t off = now > toe ? now - toe : toe - now;
    return off <= kUsableS;
}

// NOAA's copy on Amazon's servers: public, no account. `daysBack` 1: the day
// before, for the hour or two after midnight UTC when there is no new one yet.
inline void url(char *out, size_t n, time_t utc, int daysBack) {
    utc -= (time_t)daysBack * 86400;
    struct tm t;
    gmtime_r(&utc, &t);
    int y = t.tm_year + 1900, d = t.tm_yday + 1;
    snprintf(out, n, "https://noaa-cors-pds.s3.amazonaws.com/rinex/%04d/%03d/brdc%03d0.%02dn.gz", y, d, d, y % 100);
}

// ---------------------------------------------------------------- packing ---

constexpr int kSats   = 32;
constexpr int kRecord = 72;  // MSG-GPSEPH's payload
constexpr int kAid    = 56;  // AID-INI's
constexpr uint8_t kClsMsg = 0x08, kIdGpsEph = 0x07, kClsAid = 0x0B, kIdAidIni = 0x01;

inline void put32(uint8_t *p, uint32_t v) {
    for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i));
}
inline uint32_t get32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

// Where the receiver roughly is, and the time. `lat10`, `lon10`: tenths of a
// degree, or `place` false. The time comes from the internet and is good to
// well under a second; the place may be a few trips old.
inline void aidIni(uint8_t out[kAid], bool place, int lat10, int lon10, uint32_t gpsS, uint32_t us) {
    constexpr double kC = 299792458.0;
    memset(out, 0, kAid);
    double lat = lat10 / 10.0, lon = lon10 / 10.0, tow = gpsS % kWeek + us / 1e6;
    float placeVar = 30000.0f * 30000.0f;  // m^2
    float timeVar  = (float)(kC * kC);     // (1 s)^2, in units of 1/c^2
    if (place) {
        memcpy(out, &lat, 8);
        memcpy(out + 8, &lon, 8);
        memcpy(out + 36, &placeVar, 4);
    }
    memcpy(out + 24, &tow, 8);
    memcpy(out + 40, &timeVar, 4);
    uint16_t week = (uint16_t)(gpsS / kWeek);
    out[52] = (uint8_t)week;
    out[53] = (uint8_t)(week >> 8);
    // Time valid, latitude and longitude rather than X, Y, Z, no height; place valid.
    out[55] = 0x02 | 0x20 | 0x40 | (place ? 0x01 : 0);
}

// ------------------------------------------------------------------- file ---

// Reads the unzipped file, in pieces of any size.
class Rinex {
public:
    void feed(const char *p, size_t n) {
        for (size_t i = 0; i < n; i++) {
            if (p[i] == '\n') {
                line_[len_] = 0;
                line();
                len_ = 0;
            } else if (p[i] != '\r' && len_ < (int)sizeof(line_) - 1) {
                line_[len_++] = p[i];
            }
        }
    }

    // The newest set of satellite 1 to 32, if it is a healthy one.
    const uint8_t *record(int sat) const { return toe_[sat - 1] && healthy_[sat - 1] ? data_[sat - 1] : nullptr; }
    uint32_t toe(int sat) const { return toe_[sat - 1]; }  // its reference time, in GPS time
    int count() const {
        int n = 0;
        for (int s = 1; s <= kSats; s++) n += record(s) != nullptr;
        return n;
    }

private:
    enum State { Head, Body, Wrong };

    void line() {
        if (state_ == Head) {
            // Version 2, GPS. Anything else has other columns.
            if (!typed_) {
                typed_ = true;
                if (atoi(line_) != 2 || len_ < 21 || line_[20] != 'N') state_ = Wrong;
            } else if (strstr(line_, "END OF HEADER")) {
                state_ = Body;
            }
            return;
        }
        if (state_ != Body) return;
        // A set is eight lines; only its first has something in the first columns.
        bool first = len_ >= 2 && (line_[0] != ' ' || line_[1] != ' ');
        if (first) {
            sat_ = begin() ? sat_ : 0;
            row_ = 0;
        } else if (sat_) {
            row_++;
            for (int k = 0; k < 4 && row_ <= 6; k++) v_[row_ * 4 - 1 + k] = num(3 + 19 * k);
            if (row_ == 6) {
                keep();
                sat_ = 0;
            }
        }
    }

    // "26 26 12 26 22  0  0.0", then the clock's three numbers.
    bool begin() {
        sat_ = field(0, 2);
        int y = field(3, 2), mo = field(6, 2), d = field(9, 2), h = field(12, 2), mi = field(15, 2);
        int s = field(17, 3);
        for (int k = 0; k < 3; k++) v_[k] = num(22 + 19 * k);
        if (sat_ < 1 || sat_ > kSats || mo < 1 || mo > 12 || d < 1 || d > 31) return false;
        toc_ = ((uint32_t)(daysTo(2000 + y, mo, d) - 3657) * 86400 + h * 3600 + mi * 60 + s) % kWeek;
        return true;
    }

    int field(int at, int n) const {
        char b[4] = "";
        if (at < len_) snprintf(b, n + 1, "%s", line_ + at);
        return atoi(b);
    }

    // 19 columns; "D" for the exponent. NAN if empty.
    double num(int at) const {
        if (at >= len_) return NAN;
        char b[20];
        snprintf(b, sizeof(b), "%s", line_ + at);
        for (char *c = b; *c; c++)
            if (*c == 'D' || *c == 'd') *c = 'E';
        char *end;
        double v = strtod(b, &end);
        return end == b ? NAN : v;
    }

    // `v` in units of 2^-`shift` as a whole number of `bytes` bytes.
    void pack(int at, double v, int shift, int bytes, bool sign) {
        double x  = round(ldexp(v, shift));
        double hi = ldexp(1, bytes * 8 - (sign ? 1 : 0)), lo = sign ? -hi : 0;
        if (!(x >= lo && x < hi)) {
            ok_ = false;
            return;
        }
        uint64_t u = (uint64_t)(int64_t)x;
        for (int i = 0; i < bytes; i++) rec_[at + i] = (uint8_t)(u >> (8 * i));
    }
    // Radians in the file, half circles in the message.
    void angle(int at, double v, int shift, int bytes) { pack(at, v / M_PI, shift, bytes, true); }

    // The accuracy in meters as the index satellites send.
    static int accuracy(double m) {
        static const float upTo[] = {2.4f, 3.4f, 4.85f, 6.85f, 9.65f, 13.65f, 24, 48, 96, 192, 384, 768, 1536, 3072, 6144};
        int i = 0;
        while (i < 15 && !(m <= upTo[i])) i++;
        return i;
    }

    // The numbers in the file's order, `row * 4 - 1 + column`:
    //    0 af0      1 af1      2 af2
    //    3 IODE     4 Crs      5 delta n   6 M0
    //    7 Cuc      8 e        9 Cus      10 sqrt(A)
    //   11 toe     12 Cic     13 OMEGA0   14 Cis
    //   15 i0      16 Crc     17 omega    18 OMEGA dot
    //   19 IDOT    20 codes   21 week     22 L2 P flag
    //   23 accuracy 24 health 25 TGD      26 IODC
    void keep() {
        const double *v = v_;
        double toe = v[11], week = v[21];
        if (!(toe >= 0 && toe < kWeek && week >= 2000 && week < 7000)) return;
        uint32_t when = (uint32_t)week * kWeek + (uint32_t)toe;
        if (when < toe_[sat_ - 1]) return;
        // A GPS satellite is about 26,560 km from the Earth's middle.
        ok_ = v[10] > 5100 && v[10] < 5200 && v[8] < 0.1;
        memset(rec_, 0, sizeof(rec_));
        pack(4, v[10], 19, 4, false);
        pack(8, v[8], 33, 4, false);
        angle(12, v[17], 31, 4);
        angle(16, v[6], 31, 4);
        angle(20, v[15], 31, 4);
        angle(24, v[13], 31, 4);
        angle(28, v[18], 43, 4);
        angle(32, v[5], 43, 2);
        angle(34, v[19], 43, 2);
        pack(36, v[7], 29, 2, true);
        pack(38, v[9], 29, 2, true);
        pack(40, v[16], 5, 2, true);
        pack(42, v[4], 5, 2, true);
        pack(44, v[12], 29, 2, true);
        pack(46, v[14], 29, 2, true);
        pack(48, toe, -4, 2, false);
        pack(50, (int)week % 1024, 0, 2, false);
        pack(52, toc_, -4, 4, false);
        pack(56, v[0], 31, 4, true);
        pack(60, v[1], 43, 2, true);
        pack(62, v[2], 55, 1, true);
        pack(63, v[25], 31, 1, true);
        pack(64, v[26], 0, 2, false);
        rec_[66] = (uint8_t)accuracy(v[23]);
        pack(67, v[24], 0, 1, false);
        rec_[68] = (uint8_t)sat_;
        rec_[69] = 3;  // valid
        if (!ok_) return;
        // The specification calls the first four bytes reserved. In the maker's own
        // files they are the sum of the rest, says github.com/badriram/l76k-at6558-agnss.
        uint32_t sum = 0;
        for (int i = 4; i < kRecord; i += 4) sum += get32(rec_ + i);
        put32(rec_, sum);
        memcpy(data_[sat_ - 1], rec_, kRecord);
        toe_[sat_ - 1]     = when;
        healthy_[sat_ - 1] = v[24] == 0;
    }

    State state_ = Head;
    bool typed_ = false, ok_ = false;
    char line_[84];
    int len_ = 0, sat_ = 0, row_ = 0;
    uint32_t toc_ = 0;
    double v_[27] = {};
    uint8_t rec_[kRecord];
    uint8_t data_[kSats][kRecord];
    uint32_t toe_[kSats] = {};
    bool healthy_[kSats] = {};
};

// Skips the header of a .gz file; what follows is plain deflate data.
class GzipHead {
public:
    enum Result { More, Done, Bad };
    Result feed(uint8_t c) {
        static const uint8_t magic[3] = {0x1F, 0x8B, 8};
        int at = n_++;
        if (at < 3) return c == magic[at] ? More : Bad;
        if (at == 3) flags_ = c;
        if (at < 9) return More;
        if (at == 9) return next();
        if (flags_ & 4) {  // extra field: its length, then that many bytes
            if (extra_ < 2) {
                left_ |= (uint32_t)c << (8 * extra_++);
                if (extra_ < 2 || left_) return More;
            } else if (--left_) {
                return More;
            }
            flags_ &= ~4;
        } else if (flags_ & 8 || flags_ & 16) {  // name, then comment: up to a zero
            if (c) return More;
            flags_ &= flags_ & 8 ? ~8 : ~16;
        } else if (flags_ & 2) {  // two bytes of checksum
            if (++sum_ < 2) return More;
            flags_ &= ~2;
        }
        return next();
    }

private:
    Result next() const { return flags_ & 0x1E ? More : Done; }
    int n_ = 0, extra_ = 0, sum_ = 0;
    uint8_t flags_ = 0;
    uint32_t left_ = 0;
};

// ------------------------------------------------------------------ cache ---

// The copy on the SD card: this, then for each satellite its reference time
// (4 bytes) and its record.
struct CacheHead {
    static constexpr int kSize = 16;
    static constexpr uint32_t kMagic = 0x31424F47;  // "GOB1"
    uint32_t fetched = 0;  // GPS time
    uint32_t count   = 0;

    void write(uint8_t *p) const {
        put32(p, kMagic);
        put32(p + 4, fetched);
        put32(p + 8, count);
        put32(p + 12, kMagic ^ fetched ^ count);
    }
    bool read(const uint8_t *p) {
        fetched = get32(p + 4);
        count   = get32(p + 8);
        return get32(p) == kMagic && count >= 1 && count <= kSats && get32(p + 12) == (kMagic ^ fetched ^ count);
    }
};
constexpr int kEntry = 4 + kRecord;

}  // namespace gps_orbits
