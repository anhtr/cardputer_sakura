// The LoRa radio for apps (ADR 0036): a Semtech SX1262 on M5Stack's Cap
// LoRa-1262 (or the older Cap LoRa868), plugged into the Cardputer ADV's
// 14-pin header, driven through RadioLib.
//
//   SCK G40, MISO G39, MOSI G14   the SD card's SPI bus, shared
//   NSS G5, RST G3, DIO1 G4, BUSY G6
//   PI4IOE5V6408 at 0x43 on the internal I2C bus: its P0 high connects the
//   antenna switch (Cap LoRa-1262 only; the Cap LoRa868 has neither)
//
// Off until an app calls start(). Everything runs in the app's own task;
// other tasks' SD card transfers take turns through Arduino's SPI lock.
//
// Transmitting: only after arm(true), which every start() clears, only inside
// what the US allows without a license (ADR 0038), one packet per send(), and with a timeout in the radio itself,
// so it goes quiet even if this firmware stops.
//
// Undo: restore() puts the radio to sleep, disconnects the antenna switch and
// leaves NSS high, so the radio stays off the SD card's bus.
#pragma once

#include <stdint.h>

#include "lora_logic.h"

namespace lora_lab {

// NSS high, so the radio leaves the SPI bus to the SD card. main.cpp calls this
// before it mounts the card: until then the pin floats. Harmless with no cap.
void deselect();

// Resets and sets up the radio with the default settings (lora_logic.h), idle
// and disarmed. False with `err` ("no lora module", "radio: ...").
bool start(const char *&err);
void stop();
bool started();

// Changes one setting. The radio goes on receiving if it was.
bool set(lora_logic::Key k, double v, const char *&err);
const lora_logic::Settings &settings();

bool receive(const char *&err);
bool standby(const char *&err);
// The signal strength on the channel right now, in dBm. Needs receive().
bool rssi(float &dbm, const char *&err);

// `n` random bytes out of the receiver's noise, for making a secret key (app_keys.h),
// as MeshCore does it. Takes about 10 ms each.
bool noise(uint8_t *out, int n, const char *&err);

// Listens on `n` frequencies from `mhz` in steps of `step` for `dwellUs`
// each, and leaves the radio idle (receive() starts it again).
constexpr int kMaxSweep = 32;
bool sweep(float mhz, float step, int n, uint32_t dwellUs, float *dbm, const char *&err);

struct Packet {
    uint8_t data[lora_logic::kMaxLen];
    uint8_t len;
    float rssi, snr, signal;  // dBm, dB, dBm
    float freqErr;            // Hz: the sender's offset, as RadioLib works it out
    bool crcOk;
    uint32_t ms;              // millis() when it was read
};
// The oldest packet not taken yet (up to kQueue are kept), or null. Valid
// until the next call of anything here.
constexpr int kQueue = 4;
const Packet *takePacket();

// Allows send() until stop() or arm(false). Refused ("no antenna switch",
// "antenna switch is off") unless the switch reads back as on; `noSwitch` says
// that the user knows this cap has none (Cap LoRa868).
bool arm(bool on, bool noSwitch, const char *&err);
bool armed();
// Starts sending and returns at once; `airMs` is how long it takes. The radio
// receives again afterwards if it was receiving.
bool send(const uint8_t *data, int len, float &airMs, const char *&err);

struct Status {
    const char *mode;      // "off", "standby", "rx", "tx": what was asked for
    const char *chipMode;  // what the radio itself says
    uint8_t raw;           // its status byte
    uint16_t errors;       // its device errors
    uint32_t preambles, headers, headerErrs, crcErrs, packets, dropped, sent, sendErrs;
};
Status status();

struct Info {
    const char *module;  // "Cap LoRa-1262" or "no antenna switch"
    char version[17];    // the chip's own version text
};
const Info &info();

// Reads documented registers, for looking only.
bool readRegs(uint16_t addr, uint8_t *buf, int n, const char *&err);

// At the app's exit, and before the device turns itself off.
void restore();
// Once a loop: takes in packets, ends a transmission, logs settled changes.
void tick();

}  // namespace lora_lab
