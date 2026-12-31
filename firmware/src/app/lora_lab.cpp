#include "lora_lab.h"

#include <M5Unified.h>
#include <RadioLib.h>
#include <SPI.h>
#include <driver/gpio.h>

#include <new>

#include "../system/storage.h"
#include "events.h"
#include "settle_log.h"

namespace lora_lab {

using lora_logic::Key;
using lora_logic::Settings;

namespace {

// M5Stack's pin map for the Cap LoRa-1262 on the Cardputer ADV (ADR 0036).
constexpr int kNss = 5, kDio1 = 4, kRst = 3, kBusy = 6;
// As M5Stack's own example sets it up: a 3.0 V TCXO on DIO3, LDO regulator.
constexpr float kTcxoV = 3.0f;
constexpr uint32_t kSpiHz = 2000000;
// RadioLib waits this long for BUSY to drop, twice a command. The longest
// real wait is a calibration, a few ms.
constexpr uint32_t kBusyTimeoutMs = 100;

// The cap's I/O expander (register names as in M5Unified's
// PI4IOE5V6408_Class).
constexpr uint8_t kIoeAddr = 0x43;
constexpr uint8_t kIoeRegs[3] = {0x03, 0x05, 0x07};  // direction, output level, high impedance
constexpr uint32_t kI2cHz = 400000;
constexpr uint8_t kAntSw = 0x01;  // P0

// SX126x commands and registers used without RadioLib, to look for the chip.
constexpr uint8_t kCmdReadRegister = 0x1D;
constexpr uint16_t kRegVersion = 0x0320;  // 16 characters, as RadioLib's findChip()

constexpr uint32_t kRxIrqs = RADIOLIB_IRQ_RX_DEFAULT_FLAGS | (1UL << RADIOLIB_IRQ_PREAMBLE_DETECTED);

// RadioLib waits for BUSY with no limit while it calibrates, which a radio
// that fails half way would turn into a hang. Here BUSY reads low once it has
// been high for kStuckMs without a break, and stuck() says so.
class Hal : public ArduinoHal {
public:
    using ArduinoHal::ArduinoHal;
    static constexpr uint32_t kStuckMs = 300;

    uint32_t digitalRead(uint32_t pin) override {
        uint32_t v = ArduinoHal::digitalRead(pin);
        if (pin != (uint32_t)kBusy) return v;
        uint32_t now = ::millis();
        if (!v || now - last_ > 20) since_ = now;  // low, or not the same wait
        last_ = now;
        if (!v || now - since_ < kStuckMs) return v;
        stuck_ = true;
        return 0;
    }
    // Was it cut short since the last call? The wait starts over, too.
    bool takeStuck() {
        bool s = stuck_;
        stuck_ = false;
        since_ = last_ = ::millis();
        return s;
    }

private:
    uint32_t since_ = 0, last_ = 0;
    bool stuck_ = false;
};

// Gets at what RadioLib keeps for subclasses.
class Radio : public SX1262 {
public:
    using SX1262::SX1262;
    using SX126x::getDeviceErrors;
    using SX126x::getPacketStatus;
    using SX126x::getStatus;
    using SX126x::readRegister;

    // RadioLib's startTransmit() waits for BUSY with no limit and sets no
    // timeout in the chip. This one has both: the chip itself stops after
    // `timeoutMs` (in steps of 15.625 us).
    int16_t startSend(const uint8_t *data, size_t len, uint32_t timeoutMs) {
        RadioModeConfig_t cfg = {};
        cfg.transmit.data     = data;
        cfg.transmit.len      = len;
        cfg.transmit.addr     = 0;
        int16_t st = stageMode(RADIOLIB_RADIO_MODE_TX, &cfg);
        return st == RADIOLIB_ERR_NONE ? setTx(timeoutMs * 64) : st;
    }

    // getRSSI() ignores a failed read and says 0 dBm.
    int16_t readRssi(float &dbm) {
        uint8_t raw = 0;
        int16_t st  = getMod()->SPIreadStream(RADIOLIB_SX126X_CMD_GET_RSSI_INST, &raw, 1);
        dbm         = raw / -2.0f;
        return st;
    }

    // One step of a sweep: the oscillator stays on between steps. The dwell
    // counts from the chip's first real reading: until it has one it answers
    // 0xFF (-127.5 dBm), however strong the signal is.
    int16_t listenAt(float mhz, uint32_t dwellUs, uint32_t settleUs, float &dbm) {
        int16_t st = SX126x::standby(RADIOLIB_SX126X_STANDBY_XOSC, false);
        if (st == RADIOLIB_ERR_NONE) st = setFrequencyRaw(mhz);
        if (st == RADIOLIB_ERR_NONE) st = setRx(RADIOLIB_SX126X_RX_TIMEOUT_INF);
        if (st != RADIOLIB_ERR_NONE) return st;
        uint32_t t0 = ::micros();
        do {
            delayMicroseconds(100);
            st = readRssi(dbm);
        } while (st == RADIOLIB_ERR_NONE && dbm <= -127.5f && ::micros() - t0 < settleUs);
        if (st != RADIOLIB_ERR_NONE) return st;
        delayMicroseconds(dwellUs);
        return readRssi(dbm);
    }
    int16_t tune(float mhz) { return setFrequencyRaw(mhz); }
};

// Made on first use, so nothing touches the pins before an app asks.
Hal &hal() {
    static Hal h(SPI, SPISettings(kSpiHz, MSBFIRST, SPI_MODE0));
    return h;
}
Module &mod() {
    static Module m(&hal(), kNss, kDio1, kRst, kBusy);
    return m;
}
Radio &radio() {
    static Radio r(&mod());
    return r;
}

enum class Mode { Off, Standby, Rx, Tx };
Mode s_mode   = Mode::Off;
bool s_rxNext = false;  // go back to receiving once the transmission ends
bool s_armed  = false;
uint32_t s_txDeadline = 0;
Settings s_set;
float s_calMhz = 0;  // the frequency the image rejection was last calibrated for
Info s_info = {"", ""};
bool s_ioe  = false;  // the expander answered and P0 is ours
uint8_t s_ioeWas[3];
Status s_count = {};
Packet *s_queue = nullptr;  // kQueue of them while the radio is on
int s_qHead = 0, s_qLen = 0;
settle_log::SettleLog s_log;
char s_err[24];

bool fail(int16_t st, const char *&err) {
    if (st == RADIOLIB_ERR_CHIP_NOT_FOUND || st == RADIOLIB_ERR_SPI_CMD_TIMEOUT) {
        err = "radio: no answer";
    } else {
        snprintf(s_err, sizeof(s_err), "radio: error %d", (int)st);
        err = s_err;
    }
    return false;
}

bool ok(int16_t st, const char *&err) { return st == RADIOLIB_ERR_NONE || fail(st, err); }

// ---------------------------------------------------------- antenna switch ---

bool ioeRead(uint8_t reg, uint8_t &v) { return M5.In_I2C.readRegister(kIoeAddr, reg, &v, 1, kI2cHz); }
bool ioeWrite(uint8_t reg, uint8_t v) { return M5.In_I2C.writeRegister8(kIoeAddr, reg, v, kI2cHz); }

bool ioePresent() {
    for (int i = 0; i < 3; i++) {
        uint8_t id = 0;
        if (ioeRead(0x01, id) && id != 0) return true;
        delay(2);
    }
    return false;
}

// P0 to a driven high. The other pins, and what P0 was, are kept.
bool antennaOn() {
    for (int i = 0; i < 3; i++)
        if (!ioeRead(kIoeRegs[i], s_ioeWas[i])) return false;
    s_ioe = true;  // from here on there is something to put back
    return ioeWrite(kIoeRegs[1], s_ioeWas[1] | kAntSw) && ioeWrite(kIoeRegs[2], s_ioeWas[2] & ~kAntSw) &&
           ioeWrite(kIoeRegs[0], s_ioeWas[0] | kAntSw);
}

// Is P0 really a driven high now?
bool antennaIsOn() {
    uint8_t v[3];
    for (int i = 0; i < 3; i++)
        if (!ioeRead(kIoeRegs[i], v[i])) return false;
    return s_ioe && (v[0] & kAntSw) && (v[1] & kAntSw) && !(v[2] & kAntSw);
}

void antennaOff() {
    if (!s_ioe) return;
    s_ioe = false;
    ioeWrite(kIoeRegs[0], s_ioeWas[0]);
    ioeWrite(kIoeRegs[2], s_ioeWas[2]);
    ioeWrite(kIoeRegs[1], s_ioeWas[1]);
}

// ------------------------------------------------------------------ probe ---

// Is an SX1262 there? RadioLib's own search can block for 10 s when it is
// not, which would freeze the app. A reset chip drops BUSY within a few ms
// (nothing plugged in: the pull-up keeps it high) and has its version text.
bool probe() {
    pinMode(kBusy, INPUT_PULLUP);
    pinMode(kRst, OUTPUT);
    digitalWrite(kRst, LOW);
    delay(1);
    digitalWrite(kRst, HIGH);
    delay(5);
    uint32_t t0 = millis();
    while (digitalRead(kBusy)) {
        if (millis() - t0 > 50) return false;
        delay(1);
    }
    char v[17] = "";
    SPI.beginTransaction(SPISettings(kSpiHz, MSBFIRST, SPI_MODE0));
    digitalWrite(kNss, LOW);
    SPI.transfer(kCmdReadRegister);
    SPI.transfer(kRegVersion >> 8);
    SPI.transfer(kRegVersion & 0xFF);
    SPI.transfer(0);  // the status byte
    for (int i = 0; i < 16; i++) v[i] = (char)SPI.transfer(0);
    digitalWrite(kNss, HIGH);
    SPI.endTransaction();
    if (strncmp(v, RADIOLIB_SX1262_CHIP_TYPE, 6) != 0) return false;
    for (int i = 0; i < 16; i++) s_info.version[i] = (v[i] >= 32 && v[i] < 127) || !v[i] ? v[i] : '?';
    s_info.version[16] = 0;
    return true;
}

// --------------------------------------------------------------- settings ---

// Tunes, with the image calibration that frequency needs. The radio must be
// in standby.
int16_t tuneTo(float mhz) {
    if (!lora_logic::sameCalibration(mhz, s_calMhz)) {
        int16_t st = radio().calibrateImage(mhz);
        if (st != RADIOLIB_ERR_NONE) return st;
        s_calMhz = mhz;
    }
    return radio().tune(mhz);
}

int16_t apply(Key k) {
    Radio &r = radio();
    switch (k) {
        case lora_logic::kFreq: return tuneTo(s_set.freq);
        case lora_logic::kBw: return r.setBandwidth(s_set.bw);
        case lora_logic::kSf: return r.setSpreadingFactor(s_set.sf);
        case lora_logic::kCr: return r.setCodingRate(s_set.cr);
        case lora_logic::kSync: return r.setSyncWord((uint8_t)s_set.sync);
        case lora_logic::kPreamble: return r.setPreambleLength(s_set.preamble);
        case lora_logic::kCrc: return r.setCRC(s_set.crc ? 2 : 0);
        case lora_logic::kIq: return r.invertIQ(s_set.iq);
        case lora_logic::kBoost: return r.setRxBoostedGainMode(s_set.boost, true);
        case lora_logic::kLdro: {
            if (s_set.ldro != 2) return r.forceLDRO(s_set.ldro == 1);
            int16_t st = r.autoLDRO();
            return st == RADIOLIB_ERR_NONE ? r.setSpreadingFactor(s_set.sf) : st;  // writes it
        }
        case lora_logic::kPower: return r.setOutputPower((int8_t)s_set.power);
        case lora_logic::kOcp: return r.setCurrentLimit(s_set.ocp);
        default: return RADIOLIB_ERR_UNKNOWN;
    }
}

void describe(char *d, size_t n) {
    if (s_mode == Mode::Off) snprintf(d, n, "off");
    else lora_logic::describe(d, n, s_set);
}

void changed() { s_log.changed(millis()); }

bool enterRx(const char *&err) {
    int16_t st = radio().startReceive(RADIOLIB_SX126X_RX_TIMEOUT_INF, kRxIrqs, kRxIrqs);
    s_mode = st == RADIOLIB_ERR_NONE ? Mode::Rx : Mode::Standby;
    return ok(st, err);
}

bool ready(const char *&err) {
    if (s_mode == Mode::Off) err = "not started";
    else if (s_mode == Mode::Tx) err = "sending";
    else return true;
    return false;
}

// ------------------------------------------------------------ in progress ---

void readPacket() {
    Radio &r = radio();
    if (s_qLen == kQueue) {  // full: the oldest goes
        s_qHead = (s_qHead + 1) % kQueue;
        s_qLen--;
        s_count.dropped++;
    }
    Packet &p  = s_queue[(s_qHead + s_qLen) % kQueue];
    size_t len = r.getPacketLength();
    int16_t st = r.readData(p.data, len);
    if (st != RADIOLIB_ERR_NONE && st != RADIOLIB_ERR_CRC_MISMATCH) {
        r.clearIrqFlags(RADIOLIB_SX126X_IRQ_ALL);
        return;
    }
    uint32_t b    = r.getPacketStatus();
    uint8_t ps[3] = {(uint8_t)(b >> 16), (uint8_t)(b >> 8), (uint8_t)b};
    lora_logic::packetStatus(ps, p.rssi, p.snr, p.signal);
    p.len     = (uint8_t)len;
    p.freqErr = r.getFrequencyError();
    p.crcOk   = st == RADIOLIB_ERR_NONE;
    p.ms      = millis();
    s_qLen++;
    s_count.packets++;
    if (!p.crcOk) s_count.crcErrs++;
}

// Takes in what the radio did since the last call. DIO1 is high while there
// is anything, so an idle loop costs no SPI transfer.
void serviceRx() {
    if (!digitalRead(kDio1)) return;
    Radio &r     = radio();
    uint32_t irq = r.getIrqFlags();
    if (irq & RADIOLIB_SX126X_IRQ_PREAMBLE_DETECTED) s_count.preambles++;
    if (irq & RADIOLIB_SX126X_IRQ_HEADER_VALID) s_count.headers++;
    if (irq & RADIOLIB_SX126X_IRQ_HEADER_ERR) s_count.headerErrs++;
    if (irq & RADIOLIB_SX126X_IRQ_RX_DONE) readPacket();  // clears every flag
    else if (irq) r.clearIrqFlags(irq);
}

void serviceTx() {
    Radio &r  = radio();
    bool done = digitalRead(kDio1) && (r.getIrqFlags() & RADIOLIB_SX126X_IRQ_TX_DONE);
    if (!done && (int32_t)(millis() - s_txDeadline) < 0) return;
    if (done) s_count.sent++;
    else s_count.sendErrs++;
    r.finishTransmit();  // clears the flags, standby
    s_mode          = Mode::Standby;
    const char *err = "";
    if (s_rxNext) enterRx(err);
}

}  // namespace

void deselect() {
    gpio_set_level((gpio_num_t)kNss, 1);  // digitalWrite() only works after pinMode()
    pinMode(kNss, OUTPUT);
    digitalWrite(kNss, HIGH);
}

bool started() { return s_mode != Mode::Off; }
bool armed() { return s_armed; }

bool arm(bool on, bool noSwitch, const char *&err) {
    s_armed = false;
    if (!on) return true;
    if (!started()) err = "not started";
    else if (s_ioe && !antennaIsOn()) err = "antenna switch is off";
    else if (!s_ioe && !noSwitch) err = "no antenna switch";
    else s_armed = true;
    return s_armed;
}

const Settings &settings() { return s_set; }
const Info &info() { return s_info; }

bool start(const char *&err) {
    stop();
    storage::mount();  // starts the shared SPI bus if nothing has yet
    deselect();
    if (!probe()) {
        err = "no lora module";
        return false;
    }
    bool ioe      = ioePresent();
    s_info.module = ioe ? "Cap LoRa-1262" : "no antenna switch";
    if (ioe && !antennaOn()) {
        antennaOff();
        err = "antenna switch: i2c error";
        return false;
    }
    s_queue = new (std::nothrow) Packet[kQueue];
    if (!s_queue) {
        antennaOff();
        err = "not enough memory";
        return false;
    }
    s_qHead = s_qLen = 0;
    s_count = {};
    s_set   = Settings();
    s_armed = false;

    Radio &r             = radio();
    r.tcxoVoltage        = kTcxoV;
    r.useRegulatorLDO    = true;
    mod().spiConfig.timeout = kBusyTimeoutMs;
    ConfigLoRa_t cfg;
    cfg.frequency       = s_set.freq;
    cfg.bandwidth       = s_set.bw;
    cfg.spreadingFactor = s_set.sf;
    cfg.codingRate      = s_set.cr;
    cfg.syncWord        = s_set.sync;
    cfg.power           = s_set.power;
    cfg.preambleLength  = s_set.preamble;
    hal().takeStuck();
    int16_t st = r.begin(cfg);
    s_calMhz   = s_set.freq;  // begin() calibrated for it
    // begin() keeps these from an earlier app, or sets its own.
    for (Key k : {lora_logic::kCrc, lora_logic::kIq, lora_logic::kBoost, lora_logic::kLdro, lora_logic::kOcp})
        if (st == RADIOLIB_ERR_NONE) st = apply(k);
    if (hal().takeStuck()) st = RADIOLIB_ERR_CHIP_NOT_FOUND;
    s_mode = Mode::Standby;  // so that stop() undoes what was done
    if (st != RADIOLIB_ERR_NONE) {
        fail(st, err);
        stop();
        return false;
    }
    s_log.baseline("off");
    changed();
    return true;
}

void stop() {
    if (s_mode == Mode::Off) return;
    Radio &r = radio();
    r.standby();     // ends a transmission or reception at once
    r.sleep(false);  // cold: the next start resets it anyway
    deselect();      // RadioLib leaves it so; NSS low would wake it
    antennaOff();
    delete[] s_queue;
    s_queue = nullptr;
    s_qLen  = 0;
    s_armed = false;
    s_mode  = Mode::Off;
    changed();
}

bool set(Key k, double v, const char *&err) {
    if (!ready(err)) return false;
    bool rx = s_mode == Mode::Rx;
    if (rx) serviceRx();
    Settings before = s_set;
    lora_logic::put(s_set, k, v);
    int16_t st = radio().standby();
    s_mode     = Mode::Standby;
    if (st == RADIOLIB_ERR_NONE) st = apply(k);
    if (st != RADIOLIB_ERR_NONE) {
        s_set = before;
        apply(k);  // the old value again; if that fails too, the error stands
    }
    changed();
    const char *rxErr = "";
    bool back         = !rx || enterRx(rxErr);
    if (!ok(st, err)) return false;
    if (!back) err = rxErr;
    return back;
}

bool receive(const char *&err) {
    if (!ready(err)) return false;
    return s_mode == Mode::Rx || enterRx(err);
}

bool standby(const char *&err) {
    if (!ready(err)) return false;
    if (s_mode == Mode::Rx) serviceRx();
    s_mode = Mode::Standby;
    return ok(radio().standby(), err);
}

bool rssi(float &dbm, const char *&err) {
    if (!ready(err)) return false;
    if (s_mode != Mode::Rx) {
        err = "not receiving";
        return false;
    }
    return ok(radio().readRssi(dbm), err);
}

bool sweep(float mhz, float step, int n, uint32_t dwellUs, float *dbm, const char *&err) {
    if (!ready(err)) return false;
    if (s_mode == Mode::Rx) serviceRx();
    s_mode     = Mode::Standby;
    Radio &r   = radio();
    int16_t st = r.standby();
    uint32_t settle = lora_logic::settleMaxUs(s_set.bw);
    if (st == RADIOLIB_ERR_NONE) st = tuneTo(mhz);
    for (int i = 0; i < n && st == RADIOLIB_ERR_NONE; i++)
        st = r.listenAt(mhz + step * i, dwellUs, settle, dbm[i]);
    int16_t st2 = r.standby();
    if (st2 == RADIOLIB_ERR_NONE) st2 = tuneTo(s_set.freq);
    r.clearIrqFlags(RADIOLIB_SX126X_IRQ_ALL);
    return ok(st, err) && ok(st2, err);
}

bool noise(uint8_t *out, int n, const char *&err) {
    if (!ready(err)) return false;
    bool rx = s_mode == Mode::Rx;
    if (rx) serviceRx();
    s_mode     = Mode::Standby;
    bool seen[256] = {};
    int kinds      = 0;
    for (int i = 0; i < n; i++) {
        out[i] = radio().randomByte();  // leaves it in standby
        if (!seen[out[i]]) kinds++;
        seen[out[i]] = true;
    }
    radio().clearIrqFlags(RADIOLIB_SX126X_IRQ_ALL);
    if (rx && !enterRx(err)) return false;
    // A radio that doesn't answer reads all zeros or ones.
    if (kinds < n / 2) err = "radio: no noise";
    return kinds >= n / 2;
}

const Packet *takePacket() {
    if (s_mode == Mode::Rx) serviceRx();
    if (!s_queue || !s_qLen) return nullptr;
    const Packet *p = &s_queue[s_qHead];
    s_qHead         = (s_qHead + 1) % kQueue;
    s_qLen--;
    return p;
}

bool send(const uint8_t *data, int len, float &airMs, const char *&err) {
    if (!ready(err)) return false;
    double ms = lora_logic::airMs(s_set, len);
    if (!s_armed) err = "not armed";
    else if (const char *why = lora_logic::txProblem(s_set)) err = why;
    else if (len < 1 || len > lora_logic::kMaxLen) err = "1 to 255 bytes";
    else if (ms > lora_logic::kMaxAirMs) err = "over 5 s on the air";
    else {
        s_rxNext = s_mode == Mode::Rx;
        if (s_rxNext) serviceRx();
        uint32_t limit = (uint32_t)ms + 100;
        // The settings just checked go into the radio again: a setting or a
        // sweep that failed half way may have left it somewhere else.
        int16_t st = radio().standby();
        s_mode     = Mode::Standby;
        for (Key k : {lora_logic::kFreq, lora_logic::kBw, lora_logic::kPower})
            if (st == RADIOLIB_ERR_NONE) st = apply(k);
        if (st == RADIOLIB_ERR_NONE) st = radio().startSend(data, len, limit);
        if (st != RADIOLIB_ERR_NONE) {
            radio().standby();
            const char *rxErr = "";
            if (s_rxNext) enterRx(rxErr);
            s_count.sendErrs++;
            return fail(st, err);
        }
        s_mode       = Mode::Tx;
        s_txDeadline = millis() + limit + 50;
        airMs        = (float)ms;
        char d[settle_log::kTextMax];
        snprintf(d, sizeof(d), "%.3f bw%g %ddBm %dB %dms", (double)s_set.freq, (double)s_set.bw, s_set.power, len,
                 (int)(ms + 0.5));
        events::log("lora_tx", d);
        return true;
    }
    return false;
}

Status status() {
    if (s_mode == Mode::Rx) serviceRx();
    Status s           = s_count;
    const char *names[] = {"off", "standby", "rx", "tx"};
    s.mode     = names[(int)s_mode];
    s.chipMode = "?";
    s.raw      = 0;
    s.errors   = 0;
    if (started()) {
        s.raw      = radio().getStatus();
        s.chipMode = lora_logic::chipMode(s.raw);
        s.errors   = radio().getDeviceErrors();
    }
    return s;
}

bool readRegs(uint16_t addr, uint8_t *buf, int n, const char *&err) {
    if (s_mode == Mode::Off) {
        err = "not started";
        return false;
    }
    return ok(radio().readRegister(addr, buf, (uint8_t)n), err);
}

void restore() {
    stop();
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.flush(d)) events::log("lora", d);
}

void tick() {
    if (s_mode == Mode::Rx) serviceRx();
    else if (s_mode == Mode::Tx) serviceTx();
    if (!s_log.pending()) return;
    char d[settle_log::kTextMax];
    describe(d, sizeof(d));
    if (s_log.due(millis(), d)) events::log("lora", d);
}

}  // namespace lora_lab
