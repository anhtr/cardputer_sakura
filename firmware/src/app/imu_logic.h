// The BMI270 motion sensor's settings as numbers people use (Hz, g, degrees
// per second) and as the bits of its registers, with no hardware calls, so the
// host tests (tests/test_imu_logic.py) can run it. Issue #54, ADR 0035.
//
// Register layout (Bosch BMI270 datasheet, section 5):
//   ACC_CONF  0x40: bits 0-3 odr, 4-6 bwp, 7 acc_filter_perf
//   ACC_RANGE 0x41: bits 0-1 (2, 4, 8, 16 g)
//   GYR_CONF  0x42: bits 0-3 odr, 4-5 bwp, 6 gyr_noise_perf, 7 gyr_filter_perf
//   GYR_RANGE 0x43: bits 0-2 (2000, 1000, 500, 250, 125 dps)
//   PWR_CONF  0x7C: bit 0 adv_power_save
//   PWR_CTRL  0x7D: bit 1 gyr_en, 2 acc_en, 3 temp_en
#pragma once

#include <math.h>
#include <stdint.h>
#include <stdio.h>

namespace imu_logic {

// Output data rates by register code. The accelerometer takes 1..12, the
// gyroscope 6..13.
constexpr float kOdrHz[14] = {0, 0.78f, 1.56f, 3.12f, 6.25f, 12.5f, 25, 50, 100, 200, 400, 800, 1600, 3200};
constexpr int kAccOdrMin = 1, kAccOdrMax = 12;
constexpr int kGyrOdrMin = 6, kGyrOdrMax = 13;

constexpr int kAccRangeG[4]    = {2, 4, 8, 16};
constexpr int kGyrRangeDps[5]  = {2000, 1000, 500, 250, 125};

// What M5Unified leaves after its begin() (the chip's reset values, plus both
// sensors and the temperature on with power save off): this is "default".
constexpr uint8_t kDefaultAccConf  = 0xA8;  // 100 Hz, normal filter, performance
constexpr uint8_t kDefaultAccRange = 0x02;  // 8 g
constexpr uint8_t kDefaultGyrConf  = 0xA9;  // 200 Hz, normal filter, performance, noise_perf off
constexpr uint8_t kDefaultGyrRange = 0x00;  // 2000 dps
constexpr uint8_t kDefaultPwrCtrl  = 0x0E;  // temp, acc, gyr on (aux off)
constexpr uint8_t kDefaultPwrConf  = 0x00;  // adv_power_save off

// The register code for `hz` within [lo, hi], or -1. Matches to 0.5 %, so the
// rounded 0.78, 1.56 and 3.12 (or 3.1) work.
inline int odrCode(float hz, int lo, int hi) {
    for (int c = lo; c <= hi; c++) {
        if (fabsf(hz - kOdrHz[c]) <= kOdrHz[c] * 0.005f + 0.01f) return c;
    }
    return -1;
}

inline int accRangeCode(int g) {
    for (int c = 0; c < 4; c++)
        if (kAccRangeG[c] == g) return c;
    return -1;
}

inline int gyrRangeCode(int dps) {
    for (int c = 0; c < 5; c++)
        if (kGyrRangeDps[c] == dps) return c;
    return -1;
}

// One reading's size, from the range code: the 16-bit output spans +-range.
inline float accScale(uint8_t rangeReg) { return kAccRangeG[rangeReg & 3] / 32768.0f; }
inline float gyrScale(uint8_t rangeReg) {
    int c = rangeReg & 7;
    return (c < 5 ? kGyrRangeDps[c] : 125) / 32768.0f;
}

// The temperature register: 0 is 23 C, 512 per degree, 0x8000 means none.
inline bool tempValid(int16_t raw) { return raw != (int16_t)0x8000; }
inline float tempC(int16_t raw) { return 23.0f + raw / 512.0f; }

// Register values from settings. bwp: 0..7 for the accelerometer (with perf:
// 0 osr4, 1 osr2, 2 normal, 3 cic, 4-7 reserved; without: averaging of 1, 2,
// 4 .. 128 samples), 0..3 for the gyroscope (0 osr4, 1 osr2, 2 normal,
// 3 reserved). The caller checks the codes.
inline uint8_t accConf(int odr, int bwp, bool perf) {
    return (uint8_t)((odr & 0x0F) | ((bwp & 7) << 4) | (perf ? 0x80 : 0));
}
inline uint8_t gyrConf(int odr, int bwp, bool perf, bool noisePerf) {
    return (uint8_t)((odr & 0x0F) | ((bwp & 3) << 4) | (noisePerf ? 0x40 : 0) | (perf ? 0x80 : 0));
}

// Whether the datasheet lists a setting (section 4.4, ACC_CONF and GYR_CONF):
// what the app keeps behind its limit break. The firmware writes either.
//   Accelerometer, performance mode: 12.5..1600 Hz, bwp 0..3.
//   Accelerometer, low power (no perf): 0.78..400 Hz, any averaging.
//   Gyroscope: 25..3200 Hz, bwp 0..2 (3 is reserved).
inline bool accInSpec(int odr, int bwp, bool perf) {
    if (odr < kAccOdrMin || odr > kAccOdrMax || bwp < 0 || bwp > 7) return false;
    if (perf) return odr >= 5 && bwp <= 3;
    return odr <= 10;
}
inline bool gyrInSpec(int odr, int bwp) {
    return odr >= kGyrOdrMin && odr <= kGyrOdrMax && bwp >= 0 && bwp <= 2;
}

// The settings as one short text for the event log (at most 39 characters),
// e.g. "a100Hz/8g g200Hz/2000" or "a-off g-off ps steps move".
inline void describe(char *out, size_t n, uint8_t pwrCtrl, uint8_t pwrConf, uint8_t accConfReg,
                     uint8_t accRangeReg, uint8_t gyrConfReg, uint8_t gyrRangeReg, bool steps, bool motion) {
    char a[16], g[16];
    auto hz = [](uint8_t conf, char *buf, size_t len, const char *unit, int range) {
        float f = kOdrHz[conf & 0x0F];
        if (f == (int)f) snprintf(buf, len, "%dHz/%d%s", (int)f, range, unit);
        else snprintf(buf, len, "%gHz/%d%s", (double)f, range, unit);
    };
    if (pwrCtrl & 0x04) hz(accConfReg, a, sizeof(a), "g", kAccRangeG[accRangeReg & 3]);
    else snprintf(a, sizeof(a), "-off");
    int gr = gyrRangeReg & 7;
    if (pwrCtrl & 0x02) hz(gyrConfReg, g, sizeof(g), "", gr < 5 ? kGyrRangeDps[gr] : 125);
    else snprintf(g, sizeof(g), "-off");
    snprintf(out, n, "a%s g%s%s%s%s", a, g, (pwrConf & 1) ? " ps" : "", steps ? " steps" : "",
             motion ? " move" : "");
}

// Tilt from the accelerometer (g, any scale), in degrees, in the sensor's own
// axes: pitch is the X axis up or down, roll is the Y axis up or down. Flat
// with Z up reads 0, 0. (Which way X points on the Cardputer is for the app to
// show: the board's mounting isn't documented.)
inline void tilt(float ax, float ay, float az, float &pitch, float &roll) {
    const float d = 57.29578f;
    pitch = atan2f(-ax, sqrtf(ay * ay + az * az)) * d;
    roll  = atan2f(ay, az) * d;
}

}  // namespace imu_logic
