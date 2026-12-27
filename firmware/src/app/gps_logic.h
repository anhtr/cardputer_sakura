// The GPS receiver's language: what settings it takes, the commands that set
// them, which satellites this firmware may use, and what its messages mean. No
// hardware calls, so the host tests (tests/test_gps_logic.py) can run it.
// ADR 0039.
//
// From the CASIC receiver protocol specification V6.3.2 (the AT6668's maker,
// linked in the ADR): NMEA sentences in chapter 2, `$PCAS` commands with them,
// binary "CSIP" messages (CFG-*) in chapter 3.
#pragma once

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

namespace gps_logic {

// ------------------------------------------------------------- satellites ---

enum Sys { kGps, kSbas, kGlonass, kGalileo, kBeidou, kQzss, kNavic, kUnknown, kSystems };
constexpr const char *kSysNames[kSystems] = {"GPS", "WAAS", "GLONASS", "Galileo", "BeiDou", "QZSS", "NavIC", "?"};

// NMEA numbers SBAS satellites 33 to 64, their PRN less 87. Some receivers and
// versions give the PRN itself (120 and up): plainId() makes those the same.
constexpr int kSbasOffset = 87;
constexpr int kSbasFirst = 120, kSbasLast = 151;
// WAAS, the FAA's own SBAS (gps.gov, L1 C/A PRN assignments, January 2026).
// Other SBAS satellites belong to other countries.
constexpr int kWaasPrns[4] = {131, 133, 135, 138};

inline bool isWaas(int nmeaId) {
    for (int prn : kWaasPrns)
        if (nmeaId + kSbasOffset == prn) return true;
    return false;
}

// `$PCAS15` for SBAS: bit 0 is PRN 120.
inline uint32_t waasMask() {
    uint32_t m = 0;
    for (int prn : kWaasPrns) m |= 1UL << (prn - 120);
    return m;
}

// May a receiver in the US use this satellite without a license? The FCC wants
// one for every foreign navigation system except those it approved, and
// Galileo is the only one (47 CFR 25.115(b)(9), FCC 18-158, FCC 25-20; ADR
// 0039). The firmware switches the others off, and ignores them if they still
// show up.
// A number outside a system's own range is no satellite of it.
inline bool allowed(Sys sys, int nmeaId) {
    if (sys == kGps) return nmeaId >= 1 && nmeaId <= 32;
    if (sys == kGalileo) return nmeaId >= 1 && nmeaId <= 36;
    return sys == kSbas && isWaas(nmeaId);
}

// GSA and GSV give GPS and SBAS satellites under one system.
inline int plainId(Sys sys, int id) {
    return sys == kGps && id >= kSbasFirst && id <= kSbasLast ? id - kSbasOffset : id;
}
inline Sys refine(Sys sys, int nmeaId) { return sys == kGps && nmeaId > 32 && nmeaId <= 64 ? kSbas : sys; }

// The NMEA 4.10 system ID in GSA, as one hex digit.
inline Sys sysFromId(const char *id) {
    switch (id[0]) {
        case '1': return kGps;
        case '2': return kGlonass;
        case '3': return kGalileo;
        case '4': return kBeidou;
        case '5': return kQzss;
        case '6': return kNavic;
        default: return kUnknown;
    }
}

// The two letters after `$`. "GN" is a mix, so it says nothing.
inline Sys sysFromTalker(const char *t) {
    if (!strncmp(t, "GP", 2)) return kGps;
    if (!strncmp(t, "GL", 2)) return kGlonass;
    if (!strncmp(t, "GA", 2)) return kGalileo;
    if (!strncmp(t, "BD", 2) || !strncmp(t, "GB", 2)) return kBeidou;
    if (!strncmp(t, "GQ", 2)) return kQzss;
    if (!strncmp(t, "GI", 2)) return kNavic;
    return kUnknown;
}

// --------------------------------------------------------------- settings ---

struct Settings {
    bool gps = true, galileo = true, waas = false;
    int rate   = 1;  // fixes a second
    int motion = 0;  // kMotionNames
    // Sentences: 0 off, n = with every n-th fix. GGA, GSA and RMC are always on:
    // the position, and which satellites it comes from.
    int gsv = 1, gst = 1, vtg = 0, gll = 0, zda = 0;
};

enum Key {
    kKeyGps, kKeyGalileo, kKeyWaas, kKeyRate, kKeyMotion, kKeyGsv, kKeyGst, kKeyVtg, kKeyGll, kKeyZda,
    // These live in the receiver and are read back from it (Nav below).
    kKeyFixMode, kKeyMinSats, kKeyMaxSats, kKeyMinCn0, kKeyMinElev, kKeys
};
constexpr const char *kKeyNames[kKeys + 1] = {"gps", "galileo", "waas", "rate", "motion", "gsv", "gst", "vtg", "gll",
                                              "zda", "fix_mode", "min_sats", "max_sats", "min_cn0", "min_elev", nullptr};
constexpr const char *kMotionNames[8] = {"portable", "still", "walking", "car", "boat", "air <1g", "air <2g", "air <4g"};

inline bool valid(Key k, double v) {
    if (!(v == v) || v != floor(v)) return false;
    switch (k) {
        case kKeyGps:
        case kKeyGalileo:
        case kKeyWaas: return v == 0 || v == 1;
        case kKeyRate: return v == 1 || v == 2 || v == 5 || v == 10;
        case kKeyMotion: return v >= 0 && v <= 7;
        case kKeyGsv:
        case kKeyGst:
        case kKeyVtg:
        case kKeyGll:
        case kKeyZda: return v >= 0 && v <= 9;
        case kKeyFixMode: return v >= 1 && v <= 3;
        case kKeyMinSats:
        case kKeyMaxSats: return v >= 1 && v <= 50;
        case kKeyMinCn0: return v >= 0 && v <= 60;
        case kKeyMinElev: return v >= 0 && v <= 90;
        default: return false;
    }
}

inline bool isNav(Key k) { return k >= kKeyFixMode; }

inline void put(Settings &s, Key k, int v) {
    switch (k) {
        case kKeyGps: s.gps = v; break;
        case kKeyGalileo: s.galileo = v; break;
        case kKeyWaas: s.waas = v; break;
        case kKeyRate: s.rate = v; break;
        case kKeyMotion: s.motion = v; break;
        case kKeyGsv: s.gsv = v; break;
        case kKeyGst: s.gst = v; break;
        case kKeyVtg: s.vtg = v; break;
        case kKeyGll: s.gll = v; break;
        case kKeyZda: s.zda = v; break;
        default: break;
    }
}

// The settings that only the binary messages reach, as the receiver sent them:
// changing one field keeps the rest.
struct Nav {
    bool hasLimit = false, hasMode = false;
    uint8_t limit[8] = {};   // CFG-NAVLIMIT: min sats, max sats, min C/N0, min elevation, reserved
    uint8_t mode[16] = {};   // CFG-NAVMODE: motion, 2D/3D, ...

    bool has(Key k) const { return k == kKeyFixMode ? hasMode : hasLimit; }
    int get(Key k) const { return k == kKeyFixMode ? mode[1] : k == kKeyMinElev ? (int8_t)limit[3] : limit[at(k)]; }
    void set(Key k, int v) { (k == kKeyFixMode ? mode[1] : limit[at(k)]) = (uint8_t)v; }

private:
    static int at(Key k) { return k == kKeyMinSats ? 0 : k == kKeyMaxSats ? 1 : k == kKeyMinCn0 ? 2 : 3; }
};

// The settings as one short text for the event log (at most 39 characters).
// Never a position: the event log is synced.
inline void describe(char *out, size_t n, const Settings &s) {
    snprintf(out, n, "%s%s%s %dHz %s", s.gps ? "gps" : "", s.galileo ? (s.gps ? "+gal" : "gal") : "",
             s.waas ? "+waas" : "", s.rate, kMotionNames[s.motion & 7]);
}

// --------------------------------------------------------------- commands ---

inline uint8_t nmeaSum(const char *s, size_t n) {
    uint8_t c = 0;
    for (size_t i = 0; i < n; i++) c ^= (uint8_t)s[i];
    return c;
}

// "PCAS06,0" -> "$PCAS06,0*1B\r\n". Returns the length, 0 if it doesn't fit.
inline int frameNmea(char *out, size_t n, const char *body) {
    int len = snprintf(out, n, "$%s*%02X\r\n", body, nmeaSum(body, strlen(body)));
    return len > 0 && (size_t)len < n ? len : 0;
}

// Which signals to receive, as a hex mask for L1 (the only band this receiver
// has): bit 0 GPS, bit 3 Galileo E1, bit 6 SBAS. The others (1 and 4 BeiDou, 2
// GLONASS, 5 and 7 QZSS) are never set.
inline void cmdSystems(char *b, size_t n, const Settings &s) {
    snprintf(b, n, "PCAS04,%X", (s.gps ? 1 : 0) | (s.galileo ? 8 : 0) | (s.waas ? 0x40 : 0));
}
inline void cmdWaasOnly(char *b, size_t n) { snprintf(b, n, "PCAS15,5,%lX", (unsigned long)waasMask()); }
inline void cmdRate(char *b, size_t n, int hz) { snprintf(b, n, "PCAS02,%d", 1000 / hz); }
inline void cmdMotion(char *b, size_t n, int m) { snprintf(b, n, "PCAS11,%d", m); }
// GGA, GLL, GSA, GSV, RMC, VTG, ZDA, ANT, DHV, LPS, 2 reserved, UTC, GST.
inline void cmdSentences(char *b, size_t n, const Settings &s) {
    snprintf(b, n, "PCAS03,1,%d,1,%d,1,%d,%d,9,0,0,0,0,0,%d", s.gll, s.gsv, s.vtg, s.zda, s.gst);
}

constexpr uint8_t kClsAck = 0x05, kClsCfg = 0x06;
constexpr uint8_t kIdNack = 0x00, kIdAck = 0x01, kIdNavLimit = 0x0A, kIdNavMode = 0x0B;
constexpr int kMaxPayload = 64;

inline uint32_t frameSum(uint8_t cls, uint8_t id, const uint8_t *p, int len) {
    uint32_t c = ((uint32_t)id << 24) + ((uint32_t)cls << 16) + (uint32_t)len;
    for (int i = 0; i + 3 < len; i += 4)
        c += (uint32_t)p[i] | (uint32_t)p[i + 1] << 8 | (uint32_t)p[i + 2] << 16 | (uint32_t)p[i + 3] << 24;
    return c;
}

// A binary message into `out` (len + 10 bytes). A query is one with no payload.
inline int frameBinary(uint8_t *out, uint8_t cls, uint8_t id, const uint8_t *p, int len) {
    uint8_t head[6] = {0xBA, 0xCE, (uint8_t)len, (uint8_t)(len >> 8), cls, id};
    memcpy(out, head, 6);
    if (len) memcpy(out + 6, p, len);
    uint32_t c = frameSum(cls, id, p, len);
    for (int i = 0; i < 4; i++) out[6 + len + i] = (uint8_t)(c >> (8 * i));
    return len + 10;
}

// ----------------------------------------------------------------- stream ---

// Splits what the receiver sends into sentences and binary messages.
class Reader {
public:
    enum Event { None, Line, BadLine, Frame };
    static constexpr int kLineMax = 100;

    void reset() { st_ = Idle; }

    Event feed(uint8_t c) {
        switch (st_) {
            case Idle:
                if (c == '$') start('$');
                else if (c == 0xBA) st_ = Sync;
                return None;
            case Text:
                if (c == '\r' || c == '\n') {
                    line_[n_] = 0;
                    st_       = Idle;
                    return check() ? Line : BadLine;
                }
                if (c == '$') {  // the end of the last one got lost
                    line_[n_] = 0;
                    start('$');
                    return BadLine;
                }
                if (c < 32 || c > 126 || n_ >= kLineMax - 1) {
                    line_[n_] = 0;
                    st_       = c == 0xBA ? Sync : Idle;
                    return BadLine;
                }
                line_[n_++] = (char)c;
                return None;
            case Sync:
                st_ = c == 0xCE ? Head : Idle;
                n_  = 0;
                if (c == '$') start('$');
                return None;
            case Head:
                head_[n_++] = c;
                if (n_ < 4) return None;
                len_ = head_[0] | head_[1] << 8;
                n_   = 0;
                // Longer ones are nothing we asked for, or noise.
                st_ = len_ <= kMaxPayload && len_ % 4 == 0 ? Body : Idle;
                return None;
            case Body:
                body_[n_++] = c;
                if (n_ < len_ + 4) return None;
                st_ = Idle;
                uint32_t want = (uint32_t)body_[len_] | (uint32_t)body_[len_ + 1] << 8 |
                                (uint32_t)body_[len_ + 2] << 16 | (uint32_t)body_[len_ + 3] << 24;
                return want == frameSum(cls(), id(), body_, len_) ? Frame : None;
        }
        return None;
    }

    // After Line or BadLine; without the line end.
    const char *line() const { return line_; }
    // After Frame.
    uint8_t cls() const { return head_[2]; }
    uint8_t id() const { return head_[3]; }
    const uint8_t *payload() const { return body_; }
    int length() const { return len_; }

private:
    enum State { Idle, Text, Sync, Head, Body };

    void start(char c) {
        line_[0] = c;
        n_       = 1;
        st_      = Text;
    }
    bool check() const {
        const char *star = strrchr(line_, '*');
        if (!star || strlen(star) != 3) return false;
        return (uint8_t)strtoul(star + 1, nullptr, 16) == nmeaSum(line_ + 1, star - line_ - 1);
    }

    State st_ = Idle;
    char line_[kLineMax];
    uint8_t head_[4];
    uint8_t body_[kMaxPayload + 4];
    int n_ = 0, len_ = 0;
};

// ----------------------------------------------------------------- fields ---

// "ddmm.mmmmm" or "dddmm.mmmmm" in units of 1e-7 degrees (about 1 cm), with
// whole numbers only: a 32-bit float is off by up to a meter.
inline bool parseCoord(const char *s, char hemi, int32_t &out) {
    const char *dot = strchr(s, '.');
    int whole       = dot ? (int)(dot - s) : (int)strlen(s);
    if (whole < 3 || whole > 5) return false;
    int32_t deg = 0, min = 0;
    for (int i = 0; i < whole; i++) {
        if (s[i] < '0' || s[i] > '9') return false;
        int32_t &part = i < whole - 2 ? deg : min;
        part          = part * 10 + (s[i] - '0');
    }
    int64_t frac = 0;
    int digits   = 0;
    for (const char *p = dot ? dot + 1 : ""; *p && digits < 7; p++, digits++) {
        if (*p < '0' || *p > '9') return false;
        frac = frac * 10 + (*p - '0');
    }
    for (; digits < 7; digits++) frac *= 10;
    int64_t v = (int64_t)deg * 10000000 + ((int64_t)min * 10000000 + frac + 30) / 60;
    if (v > (int64_t)1800000000 || min > 59) return false;
    if (hemi == 'S' || hemi == 'W') v = -v;
    else if (hemi != 'N' && hemi != 'E') return false;
    out = (int32_t)v;
    return true;
}

struct Fix {
    bool valid = false;
    int quality = 0;       // GGA: 0 none, 1 GPS, 2 corrected (WAAS), 6 estimated
    char mode = 'N';       // RMC: A on its own, D corrected, E estimated, N none
    int dims = 1;          // 1 none, 2 = 2D, 3 = 3D
    int used = 0;          // satellites in the fix, as GGA counts them
    int32_t lat = 0, lon = 0;  // 1e-7 degrees
    float alt = NAN, geoid = NAN;    // m above mean sea level; m of that above the ellipsoid
    float speed = NAN, course = NAN; // m/s, degrees true
    float pdop = NAN, hdop = NAN, vdop = NAN;
    float rms = NAN, errLat = NAN, errLon = NAN, errAlt = NAN;  // GST: m, one sigma
    int hour = -1, minute = 0, second = 0;  // UTC, once the receiver knows it
    int day = 0, month = 0, year = 0;
};

struct Sat {
    uint8_t sys;
    uint8_t id;       // as NMEA numbers it
    int8_t elev;      // degrees, -1 unknown
    int16_t azim;     // degrees, -1 unknown
    uint8_t cn0;      // dB-Hz, 0 not tracked
};

constexpr int kMaxSats = 40;

// What the sentences add up to. The caller gives it each good sentence, and
// calls settle() when the receiver pauses. A position only counts once its own
// GSA sentences said which satellites it comes from, and all are allowed.
class Model {
public:
    // Position: Ok if the fix it belongs to turns out to be (`verdicts`).
    enum Verdict { Ok, Position, Blocked };

    Fix fix;               // the last whole one
    uint32_t fixMs = 0;    // when; 0 = none yet
    uint32_t seq = 0;      // goes up with each
    uint32_t verdicts = 0; // goes up when the Position sentences so far were judged,
    bool released = false; // and whether they may be shown
    bool held = false;     // a fix came from satellites that are not allowed
    bool position = false; // the receiver has one, whether or not it counts yet; not one it only carries on
    uint32_t blocked = 0;  // sentences about such satellites, once the limit had time to work
    char antenna[8] = "";  // "OK", "OPEN", "SHORT"
    char software[40] = "", hardware[40] = "", chip[48] = "", systems[16] = "", signals[40] = "";

    // Everything about position and satellites is forgotten, and nothing
    // counts until `quietMs` from now: the receiver is being told its limits.
    void restart(uint32_t now, uint32_t quietMs) {
        fix = next_ = Fix();
        fixMs = 0;
        held = position = dirty_ = false;
        nSats_ = nStage_ = stageNext_ = 0;
        gotGga_ = gotRmc_ = tainted_ = false;
        judge(false);
        dropErrors();
        foreignSeen_ = foreignUsed_ = false;
        for (auto &u : used_) u = Used();
        quietUntil_ = now + quietMs;
        quiet_      = true;
    }

    bool foreign(uint32_t now, uint32_t withinMs) const { return foreignSeen_ && now - foreignMs_ < withinMs; }

    Verdict sentence(const char *line, uint32_t now) {
        if (quiet_ && (int32_t)(now - quietUntil_) >= 0) quiet_ = false;
        char buf[Reader::kLineMax];
        char *f[kFields];
        int n = split(line, buf, f);
        if (n < 2 || strlen(f[0]) < 5) return Ok;
        const char *type = f[0] + 2;
        if (!strcmp(type, "TXT")) {
            text(line);
            return Ok;
        }
        if (!strcmp(type, "GSA")) return n >= 18 ? gsa(f, n, now) : Ok;
        if (!strcmp(type, "GSV")) return n >= 4 ? gsv(f, n, now) : Ok;
        bool g = !strcmp(type, "GGA") && n >= 12, m = !strcmp(type, "RMC") && n >= 13,
             e = !strcmp(type, "GST") && n >= 9;
        if (!g && !m && !e && strcmp(type, "GLL") && strcmp(type, "VTG")) return Ok;  // no position in it
        // The talker names a system when the fix comes from that one alone.
        Sys sys = sysFromTalker(f[0]);
        if (strncmp(f[0], "GN", 2) != 0 && sys != kGps && sys != kGalileo) return useForeign(now);
        if (g) gga(f, now);
        else if (m) rmc(f, now);
        else if (e) gst(f, now);
        return quiet_ || usedForeign(now) ? Blocked : Position;
    }

    // A sentence arrived damaged. It may have named other satellites, so the fix it
    // came with doesn't count.
    void damaged() { tainted_ = true; }

    // The receiver paused. What is still missing may come yet.
    void settle(uint32_t now) { publish(now, false); }

    // The error estimates (GST) are off: the last ones say nothing any more.
    void dropErrors() { errors_ = Errors(); }

    // Satellites last listed within 12 s (GSV can come with every 9th fix).
    int satellites(Sat *out, bool *used, uint32_t now) const {
        int n = 0;
        for (int i = 0; i < nSats_; i++) {
            Sys g = group((Sys)sats_[i].sys);
            if (now - gsvMs_[g] > 12000) continue;
            out[n]  = sats_[i];
            used[n] = isUsed(g, sats_[i].id);
            n++;
        }
        return n;
    }

private:
    static constexpr int kFields = 28;
    struct Used {
        uint32_t epoch = 0;
        uint64_t ids   = 0;  // bit = NMEA id, up to 63; GPS and SBAS share one list
        bool any       = false;
    };

    static Sys group(Sys s) { return s == kSbas ? kGps : s; }

    static int split(const char *line, char *buf, char **f) {
        strncpy(buf, line + 1, Reader::kLineMax - 1);
        buf[Reader::kLineMax - 1] = 0;
        if (char *star = strrchr(buf, '*')) *star = 0;
        int n   = 0;
        char *p = buf;
        while (n < kFields) {
            f[n++]  = p;
            char *c = strchr(p, ',');
            if (!c) break;
            *c = 0;
            p  = c + 1;
        }
        return n;
    }

    static float num(const char *s) { return *s ? strtof(s, nullptr) : NAN; }
    static int two(const char *s) { return (s[0] - '0') * 10 + (s[1] - '0'); }
    static bool digits(const char *s, int n) {
        for (int i = 0; i < n; i++)
            if (s[i] < '0' || s[i] > '9') return false;
        return true;
    }

    void judge(bool ok) {
        released = ok;
        verdicts++;
    }

    // Are the satellites of this very fix known, one at least?
    bool proven() const {
        for (auto &u : used_)
            if (u.epoch == epoch_ && u.ids) return true;
        return false;
    }

    // `over`: the next fix began, so nothing more comes for this one.
    void publish(uint32_t now, bool over) {
        if (!dirty_) return;
        bool foreign = usedForeign(now);
        // Without its RMC there is no position; without its GSA, no telling
        // whose satellites it was made with.
        bool whole = gotRmc_ && (!next_.valid || (proven() && !tainted_));
        if (!whole && !foreign && !quiet_ && !over) return;
        dirty_ = false;
        judge(whole && !foreign && !quiet_);
        if (quiet_ || (!whole && !foreign)) return;
        held = foreign;
        if (held) {
            hold();
        } else {
            fix = next_;
            if (gotGga_ && !fix.quality) fix.valid = false;
            if (fix.valid && errors_.ms && now - errors_.ms < kErrorsMs) {
                fix.rms = errors_.rms, fix.errLat = errors_.lat, fix.errLon = errors_.lon, fix.errAlt = errors_.alt;
            }
        }
        fixMs = now ? now : 1;
        seq++;
    }

    // Nothing of the position is left, only the time.
    void hold() {
        Fix none;
        none.hour = next_.hour, none.minute = next_.minute, none.second = next_.second;
        none.day = next_.day, none.month = next_.month, none.year = next_.year;
        fix = none;
    }

    // Each fix's sentences carry its time: a new one starts the next fix.
    void epoch(const char *t, uint32_t now) {
        if (strncmp(t, time_, sizeof(time_) - 1) != 0) {
            publish(now, true);
            strncpy(time_, t, sizeof(time_) - 1);
            epoch_++;
            next_   = Fix();
            gotGga_ = gotRmc_ = tainted_ = false;
        }
        dirty_ = true;
        if (digits(t, 6)) next_.hour = two(t), next_.minute = two(t + 2), next_.second = two(t + 4);
    }

    void gga(char **f, uint32_t now) {
        epoch(f[1], now);
        gotGga_       = true;
        next_.quality = atoi(f[6]);
        next_.used    = atoi(f[7]);
        next_.hdop    = num(f[8]);
        next_.alt     = num(f[9]);
        next_.geoid   = num(f[11]);
        if (!next_.quality) next_.alt = next_.geoid = NAN;
    }

    void rmc(char **f, uint32_t now) {
        epoch(f[1], now);
        int32_t lat = 0, lon = 0;
        gotRmc_      = true;
        next_.valid  = f[2][0] == 'A' && parseCoord(f[3], f[4][0], lat) && parseCoord(f[5], f[6][0], lon);
        next_.lat    = next_.valid ? lat : 0;
        next_.lon    = next_.valid ? lon : 0;
        next_.speed  = next_.valid ? num(f[7]) * 0.514444f : NAN;
        next_.course = next_.valid ? num(f[8]) : NAN;
        next_.mode   = f[12][0] ? f[12][0] : 'N';
        position |= next_.valid && next_.mode != 'E';  // E: worked out from an earlier fix
        if (digits(f[9], 6)) {
            next_.day = two(f[9]), next_.month = two(f[9] + 2), next_.year = 2000 + two(f[9] + 4);
        }
    }

    void gst(char **f, uint32_t now) {
        epoch(f[1], now);
        errors_ = {num(f[2]), num(f[6]), num(f[7]), num(f[8]), now ? now : 1};
    }

    Verdict gsa(char **f, int n, uint32_t now) {
        Sys sys = n >= 19 && f[18][0] ? sysFromId(f[18]) : sysFromTalker(f[0]);
        Used &u = used_[sys];
        if (u.epoch != epoch_) u = Used();
        u.epoch   = epoch_;
        int bad = 0;
        for (int i = 3; i < 15; i++) {
            if (!f[i][0]) continue;
            int id = plainId(sys, atoi(f[i]));
            if (!allowed(refine(sys, id), id)) bad++;
            else u.ids |= 1ULL << id;
            u.any = true;
        }
        if (bad) return useForeign(now);
        next_.dims = atoi(f[2]);
        next_.pdop = num(f[15]);
        next_.vdop = num(f[17]);
        dirty_     = true;
        return Ok;
    }

    Verdict gsv(char **f, int n, uint32_t now) {
        Sys sys = sysFromTalker(f[0]);
        int count = atoi(f[1]), at = atoi(f[2]);
        bool whole = at == 1 || (sys == stageSys_ && at == stageNext_ && count == stageCount_);
        if (at == 1) {
            nStage_     = 0;
            stageSys_   = sys;
            stageCount_ = count;
        }
        stageNext_ = whole && at < count ? at + 1 : 0;  // 0: one was lost, wait for a first one
        int bad    = 0;
        for (int i = 4; i + 3 < n; i += 4) {
            if (!f[i][0]) continue;
            int id = plainId(sys, atoi(f[i]));
            Sys s  = refine(sys, id);
            if (!allowed(s, id)) {
                bad++;
                continue;
            }
            if (!whole || nStage_ == kStage) continue;
            Sat &t = stage_[nStage_++];
            t.sys  = (uint8_t)s;
            t.id   = (uint8_t)id;
            t.elev = f[i + 1][0] ? (int8_t)atoi(f[i + 1]) : -1;
            t.azim = f[i + 2][0] ? (int16_t)atoi(f[i + 2]) : -1;
            t.cn0  = (uint8_t)atoi(f[i + 3]);
        }
        if (whole && at == count) commit(sys, now);
        return bad ? refuse(now) : Ok;
    }

    // Puts one system's satellites in place of its earlier ones.
    void commit(Sys sys, uint32_t now) {
        int n = 0;
        for (int i = 0; i < nSats_; i++)
            if (group((Sys)sats_[i].sys) != sys) sats_[n++] = sats_[i];
        for (int i = 0; i < nStage_ && n < kMaxSats; i++) sats_[n++] = stage_[i];
        nSats_      = n;
        nStage_     = 0;
        gsvMs_[sys] = now;
    }

    Verdict refuse(uint32_t now) {
        foreignSeen_ = true;
        foreignMs_   = now;
        if (!quiet_) blocked++;
        return Blocked;
    }

    // In the fix, not only in view: what was shown of it goes at once.
    Verdict useForeign(uint32_t now) {
        foreignUsed_   = true;
        foreignUsedMs_ = now;
        if (!quiet_) {
            held = dirty_ = true;
            hold();
        }
        return refuse(now);
    }

    bool usedForeign(uint32_t now) const { return foreignUsed_ && now - foreignUsedMs_ < 3000; }

    bool isUsed(Sys g, int id) const {
        const Used &u = used_[g];
        return u.any && epoch_ - u.epoch <= 1 && (u.ids >> id & 1);
    }

    // "$GPTXT,01,01,02,SW=URANUS6,V6.1.0.0*1F": the text may hold commas.
    void text(const char *line) {
        const char *p = line;
        for (int i = 0; i < 4; i++) {
            p = strchr(p, ',');
            if (!p) return;
            p++;
        }
        struct {
            const char *tag;
            char *out;
            size_t n;
        } to[] = {{"SW=", software, sizeof(software)}, {"HW=", hardware, sizeof(hardware)}, {"IC=", chip, sizeof(chip)},
                  {"MO=", systems, sizeof(systems)},   {"SM=", signals, sizeof(signals)},
                  {"ANTENNA ", antenna, sizeof(antenna)}};
        for (auto &t : to) {
            size_t l = strlen(t.tag);
            if (strncmp(p, t.tag, l) != 0) continue;
            snprintf(t.out, t.n, "%s", p + l);
            if (char *star = strrchr(t.out, '*')) *star = 0;
        }
    }

    struct Errors {
        float rms = NAN, lat = NAN, lon = NAN, alt = NAN;
        uint32_t ms = 0;
    };
    static constexpr uint32_t kErrorsMs = 9500;  // with every 9th fix at 1 a second

    static constexpr int kStage = 24;
    Fix next_;
    Errors errors_;
    bool gotGga_ = false, gotRmc_ = false, tainted_ = false;  // of the fix being put together
    bool dirty_ = false, quiet_ = false;
    uint32_t quietUntil_ = 0;
    char time_[12] = "";
    uint32_t epoch_ = 2;
    Used used_[kSystems];
    bool foreignSeen_ = false, foreignUsed_ = false;
    uint32_t foreignMs_ = 0, foreignUsedMs_ = 0;
    Sat sats_[kMaxSats], stage_[kStage];
    int nSats_ = 0, nStage_ = 0;
    Sys stageSys_ = kUnknown;
    int stageNext_ = 0, stageCount_ = 0;
    uint32_t gsvMs_[kSystems] = {};
};

}  // namespace gps_logic
