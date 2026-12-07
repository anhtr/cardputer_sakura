// The motion sensor for apps (issue #54, ADR 0035): a Bosch BMI270
// accelerometer and gyroscope on the internal I2C bus (SDA G8, SCL G9, shared
// with the keyboard controller and the audio codec), at 0x68 or 0x69.
//
// M5Unified sets it up at boot (M5.Imu.begin(): soft reset, the 8 KB feature
// config, both sensors and the temperature on, power save off) and nothing in
// the firmware reads it after that. This file talks to its registers through
// M5.In_I2C, the same driver and task as the keyboard, so the two never
// collide; a read only makes the next keyboard poll wait for it.
//
// Undo: restore() runs M5.Imu.begin() again if the app changed anything,
// which puts back exactly the boot state. api::cleanup() calls it.
//
// Every register read is checked, and a function fails ("i2c error") rather
// than report a value it could not read.
#pragma once

#include <stdint.h>

namespace imu_lab {

// The setters return false with `err` ("no imu", "i2c error"). A setter that
// failed may have written part of what it was given: read info() back.
// Codes as in imu_logic.h.
bool setAccel(int odr, int range, int bwp, bool perf, const char *&err);
bool setGyro(int odr, int range, int bwp, bool perf, bool noisePerf, const char *&err);
bool setPower(bool acc, bool gyro, bool temp, bool powerSave, const char *&err);

// Built-in features, read by polling (the interrupt pins' wiring is not
// documented, so they stay off): 0 the step counter, 1 any-motion and
// no-motion together.
enum Feature { kSteps = 0, kMotion = 1 };
bool setFeature(Feature f, bool on, const char *&err);

// The last sample of each sensor, in g and degrees per second.
bool read(float a[3], float g[3], const char *&err);
// Degrees C; false if the sensor is off, has no reading yet or can't be read.
bool temp(float &c);
// Steps counted, and whether any-motion / no-motion fired since the last call
// (the chip clears its status on read).
bool events(uint32_t &steps, bool &moved, bool &still, const char *&err);

struct Info {
    uint8_t addr, chipId;
    uint8_t pwrCtrl, pwrConf, accConf, accRange, gyrConf, gyrRange;
    uint8_t errReg, status;
    bool steps, motion;  // the features the app turned on
};
bool info(Info &out, const char *&err);

// The boot setup again (about 0.3 s), whatever the app did: imu.reset().
// False with `err` if the sensor didn't answer.
bool reset(const char *&err);
// At the app's exit: the boot setup again if the app changed anything (or a
// setup failed and is still owed); logs the change.
void restore();

// Once a loop: logs an `imu` event once a change settles (settle_log.h).
void tick();

}  // namespace imu_lab
