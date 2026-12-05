#include "imu_lab.h"

#include <M5Unified.h>

#include "events.h"
#include "imu_logic.h"
#include "settle_log.h"

namespace imu_lab {

namespace {

constexpr uint32_t kI2cHz = 400000;  // as M5Unified's driver
constexpr uint8_t kChipId = 0x24;

// Registers (BMI270 datasheet, section 5).
constexpr uint8_t kRegChipId     = 0x00;
constexpr uint8_t kRegErr        = 0x02;
constexpr uint8_t kRegStatus     = 0x03;
constexpr uint8_t kRegAccX       = 0x0C;  // acc x, y, z then gyr x, y, z: 12 bytes
constexpr uint8_t kRegIntStatus0 = 0x1C;  // feature events, cleared on read
constexpr uint8_t kRegTemp       = 0x22;
constexpr uint8_t kRegFeatPage   = 0x2F;
constexpr uint8_t kRegFeatures   = 0x30;  // 16 bytes of the selected page
constexpr uint8_t kRegAccConf    = 0x40;
constexpr uint8_t kRegAccRange   = 0x41;
constexpr uint8_t kRegGyrConf    = 0x42;
constexpr uint8_t kRegGyrRange   = 0x43;
constexpr uint8_t kRegInt1MapFeat = 0x56;
constexpr uint8_t kRegPwrConf    = 0x7C;
constexpr uint8_t kRegPwrCtrl    = 0x7D;

// Feature pages of the BMI270 config M5Unified uploads (Bosch's
// BMI270_SensorAPI, bmi270.c): where each feature's words start.
constexpr uint8_t kPageStepOut  = 0;  // step count, 4 bytes at 0
constexpr uint8_t kPageAnyMot   = 1;  // any-motion at 0x0C
constexpr uint8_t kPageNoMot    = 2;  // no-motion at 0x00
constexpr uint8_t kPageStepConf = 6;  // step counter enable: byte 0x03, bit 4
constexpr uint8_t kAnyMotAt = 0x0C, kNoMotAt = 0x00;
constexpr uint8_t kStepEnByte = 0x03, kStepEnBit = 0x10;

// Any-motion and no-motion settings (both: three axes, duration in 20 ms
// steps, threshold in 1/2048 g). Any-motion: a change of 83 mg for 100 ms
// (Bosch's defaults); no-motion: under 41 mg for 1 s.
constexpr uint16_t kAnyMotDur = 5, kAnyMotThr = 0xAA;
constexpr uint16_t kNoMotDur = 50, kNoMotThr = 0x55;

// INT_STATUS_0 and INT1_MAP_FEAT bits.
constexpr uint8_t kIntStep = 0x02, kIntNoMot = 0x20, kIntAnyMot = 0x40;

uint8_t s_addr     = 0;      // 0 until found
bool s_dirty       = false;  // the app wrote something since the last restore
bool s_steps       = false;
bool s_motion      = false;
bool s_started     = false;  // the log has its baseline
settle_log::SettleLog s_log;
char s_desc[settle_log::kTextMax] = "";  // the settings after the last change

bool find() {
    if (s_addr) return true;
    for (uint8_t a : {(uint8_t)0x68, (uint8_t)0x69}) {
        if (M5.In_I2C.readRegister8(a, kRegChipId, kI2cHz) == kChipId) {
            s_addr = a;
            return true;
        }
    }
    return false;
}

uint8_t rd8(uint8_t reg) { return M5.In_I2C.readRegister8(s_addr, reg, kI2cHz); }
bool wr8(uint8_t reg, uint8_t v) { return M5.In_I2C.writeRegister8(s_addr, reg, v, kI2cHz); }
bool rd(uint8_t reg, uint8_t *buf, size_t n) { return M5.In_I2C.readRegister(s_addr, reg, buf, n, kI2cHz); }
bool wr(uint8_t reg, const uint8_t *buf, size_t n) { return M5.In_I2C.writeRegister(s_addr, reg, buf, n, kI2cHz); }

void describe(char *d, size_t n) {
    uint8_t r[4] = {0, 0, 0, 0};
    rd(kRegAccConf, r, 4);
    imu_logic::describe(d, n, rd8(kRegPwrCtrl), rd8(kRegPwrConf), r[0], r[1], r[2], r[3], s_steps, s_motion);
}

// Before a write: the baseline for the log is the state the app found.
bool begin(const char *&err) {
    if (!find()) {
        err = "no imu";
        return false;
    }
    if (!s_started) {
        char d[settle_log::kTextMax];
        describe(d, sizeof(d));
        s_log.baseline(d);
        s_started = true;
    }
    s_dirty = true;
    return true;
}

// Writes with advanced power save off: with it on, the chip needs 450 us
// between writes (datasheet 4.5.1). Puts it back after.
template <typename F>
bool awake(F writes) {
    uint8_t conf = rd8(kRegPwrConf);
    if (conf & 1) {
        wr8(kRegPwrConf, conf & ~1);
        delayMicroseconds(1000);
    }
    bool ok = writes();
    if (conf & 1) {
        delayMicroseconds(1000);
        wr8(kRegPwrConf, conf);
    }
    return ok;
}

bool done(bool ok, const char *&err) {
    if (!ok) err = "i2c error";
    describe(s_desc, sizeof(s_desc));  // once per change, not in every tick()
    s_log.changed(millis());
    return ok;
}

// Changes 16 bytes of a feature page in place.
template <typename F>
bool editPage(uint8_t page, F edit) {
    uint8_t buf[16];
    if (!wr8(kRegFeatPage, page) || !rd(kRegFeatures, buf, 16)) return false;
    edit(buf);
    return wr8(kRegFeatPage, page) && wr(kRegFeatures, buf, 16);
}

void putWord(uint8_t *b, uint16_t v) {
    b[0] = v & 0xFF;
    b[1] = v >> 8;
}

}  // namespace

bool setAccel(int odr, int range, int bwp, bool perf, const char *&err) {
    if (!begin(err)) return false;
    uint8_t conf = imu_logic::accConf(odr, bwp, perf);
    bool ok = awake([&] { return wr8(kRegAccConf, conf) && wr8(kRegAccRange, (uint8_t)(range & 3)); });
    return done(ok, err);
}

bool setGyro(int odr, int range, int bwp, bool perf, bool noisePerf, const char *&err) {
    if (!begin(err)) return false;
    uint8_t conf = imu_logic::gyrConf(odr, bwp, perf, noisePerf);
    bool ok = awake([&] { return wr8(kRegGyrConf, conf) && wr8(kRegGyrRange, (uint8_t)(range & 7)); });
    return done(ok, err);
}

bool setPower(bool acc, bool gyro, bool temp, bool powerSave, const char *&err) {
    if (!begin(err)) return false;
    uint8_t ctrl = (gyro ? 0x02 : 0) | (acc ? 0x04 : 0) | (temp ? 0x08 : 0);
    // PWR_CTRL first with power save off, then power save as asked.
    bool ok = awake([&] { return wr8(kRegPwrCtrl, ctrl); });
    delayMicroseconds(1000);
    uint8_t conf = rd8(kRegPwrConf);
    ok = ok && wr8(kRegPwrConf, powerSave ? (conf | 1) : (conf & ~1));
    return done(ok, err);
}

bool setFeature(Feature f, bool on, const char *&err) {
    if (!begin(err)) return false;
    bool ok = awake([&] {
        uint8_t map = rd8(kRegInt1MapFeat);
        if (f == kSteps) {
            bool w = editPage(kPageStepConf, [&](uint8_t *b) {
                b[kStepEnByte] = on ? (b[kStepEnByte] | kStepEnBit) : (b[kStepEnByte] & ~kStepEnBit);
            });
            map = on ? (map | kIntStep) : (map & ~kIntStep);
            return w && wr8(kRegInt1MapFeat, map);
        }
        uint16_t en = on ? 0x8000 : 0;
        bool w = editPage(kPageAnyMot, [&](uint8_t *b) {
            putWord(b + kAnyMotAt, kAnyMotDur | 0xE000);  // x, y and z
            putWord(b + kAnyMotAt + 2, kAnyMotThr | en);
        });
        w = w && editPage(kPageNoMot, [&](uint8_t *b) {
            putWord(b + kNoMotAt, kNoMotDur | 0xE000);
            putWord(b + kNoMotAt + 2, kNoMotThr | en);
        });
        map = on ? (map | kIntAnyMot | kIntNoMot) : (map & ~(kIntAnyMot | kIntNoMot));
        return w && wr8(kRegInt1MapFeat, map);
    });
    if (ok) (f == kSteps ? s_steps : s_motion) = on;
    return done(ok, err);
}

bool read(float a[3], float g[3], const char *&err) {
    if (!find()) {
        err = "no imu";
        return false;
    }
    uint8_t ranges[4];
    int16_t raw[6];
    // The ranges are read each time (2 bytes) so the scale is never stale.
    if (!rd(kRegAccConf, ranges, 4) || !rd(kRegAccX, (uint8_t *)raw, 12)) {
        err = "i2c error";
        return false;
    }
    float as = imu_logic::accScale(ranges[1]), gs = imu_logic::gyrScale(ranges[3]);
    for (int i = 0; i < 3; i++) {
        a[i] = raw[i] * as;
        g[i] = raw[3 + i] * gs;
    }
    return true;
}

bool temp(float &c) {
    if (!find() || !(rd8(kRegPwrCtrl) & 0x08)) return false;
    int16_t raw;
    if (!rd(kRegTemp, (uint8_t *)&raw, 2) || !imu_logic::tempValid(raw)) return false;
    c = imu_logic::tempC(raw);
    return true;
}

bool events(uint32_t &steps, bool &moved, bool &still, const char *&err) {
    if (!find()) {
        err = "no imu";
        return false;
    }
    uint8_t st = rd8(kRegIntStatus0);
    moved = st & kIntAnyMot;
    still = st & kIntNoMot;
    uint8_t b[4] = {0, 0, 0, 0};
    if (!wr8(kRegFeatPage, kPageStepOut) || !rd(kRegFeatures, b, 4)) {
        err = "i2c error";
        return false;
    }
    steps = b[0] | (b[1] << 8) | (b[2] << 16) | ((uint32_t)b[3] << 24);
    return true;
}

bool info(Info &out, const char *&err) {
    if (!find()) {
        err = "no imu";
        return false;
    }
    uint8_t r[4] = {0, 0, 0, 0};
    out.addr   = s_addr;
    out.chipId = rd8(kRegChipId);
    out.errReg = rd8(kRegErr);
    out.status = rd8(kRegStatus);
    if (!rd(kRegAccConf, r, 4)) {
        err = "i2c error";
        return false;
    }
    out.accConf  = r[0];
    out.accRange = r[1];
    out.gyrConf  = r[2];
    out.gyrRange = r[3];
    out.pwrConf  = rd8(kRegPwrConf);
    out.pwrCtrl  = rd8(kRegPwrCtrl);
    out.steps    = s_steps;
    out.motion   = s_motion;
    return true;
}

bool restore(const char *&err) {
    bool ok = true;
    if (s_dirty) {
        // A soft reset and the feature config again, as at boot: every
        // register and feature goes back.
        ok = M5.Imu.begin(&M5.In_I2C, M5.getBoard());
        if (!ok) err = "no imu";
        s_dirty = s_steps = s_motion = false;
        s_log.changed(millis());
    }
    if (s_started && s_addr) {
        char d[settle_log::kTextMax];
        describe(d, sizeof(d));
        if (s_log.flush(d)) events::log("imu", d);
    }
    s_started = false;  // the next app starts from a fresh baseline
    return ok;
}

void restore() {
    const char *err = "";
    restore(err);
}

void tick() {
    if (s_log.pending() && s_log.due(millis(), s_desc)) events::log("imu", s_desc);
}

}  // namespace imu_lab
