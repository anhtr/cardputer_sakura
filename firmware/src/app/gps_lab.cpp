#include "gps_lab.h"

#include <Arduino.h>
#include <driver/gpio.h>
#include <driver/uart.h>

#include <new>

#include "events.h"
#include "settle_log.h"

namespace gps_lab {

using namespace gps_logic;

namespace {

// M5Stack's pin map for the Cap LoRa-1262 on the Cardputer ADV (ADR 0039).
constexpr gpio_num_t kTx = GPIO_NUM_13, kRx = GPIO_NUM_15;
constexpr uart_port_t kPort = UART_NUM_1;
// About 0.35 s at full speed: an SD card write can hold up the loop.
constexpr int kRxBuffer = 4096;

// The module's own speed first; the others only if something else (another
// firmware) changed it.
constexpr int kBaud        = 115200;
constexpr int kBauds[]     = {kBaud, 9600, 38400, 57600, 460800, 230400, 19200, 4800};
constexpr int kBaudCount   = sizeof(kBauds) / sizeof(kBauds[0]);
constexpr uint32_t kDwellMs = 1400;  // longer than a fix interval of 1 s

constexpr uint32_t kGapMs      = 60;    // between two commands
constexpr uint32_t kAnswerMs   = 400;   // for a binary message
constexpr uint32_t kRestartMs  = 500;   // what still comes after a restart command is from before
constexpr uint32_t kRebootMs   = 3000;  // the longest wait for a restarted receiver to speak
constexpr uint32_t kQuietMs    = 2500;  // no positions until the limits are in
constexpr uint32_t kSilentMs   = 5000;  // then it is looked for again
constexpr uint32_t kRepeatMs   = 5000;  // the limit again, while other systems show up

// What is still to be told or asked, in this order: the limits come first.
enum Step {
    kStepWaas, kStepSystems, kStepVersion, kStepSentences, kStepRate, kStepMotion,
    kStepSetMode, kStepSetLimit, kStepGetMode, kStepGetLimit,
    kStepAskSoftware, kStepAskHardware, kStepAskChip, kStepAskSystems, kStepAskSignals, kSteps
};
constexpr uint32_t flag(Step s) { return 1UL << s; }
constexpr uint32_t kSetUp = flag(kStepWaas) | flag(kStepSystems) | flag(kStepVersion) | flag(kStepSentences) |
                            flag(kStepRate) | flag(kStepMotion) | flag(kStepGetMode) | flag(kStepGetLimit);
constexpr uint32_t kAskAll = flag(kStepAskSoftware) | flag(kStepAskHardware) | flag(kStepAskChip) |
                             flag(kStepAskSystems) | flag(kStepAskSignals);

enum class State { Search, Run };

// All of it only exists while an app uses the receiver.
struct Gps {
    State state = State::Search;
    int baudAt  = 0;
    bool silent = false;      // every speed was tried once
    uint32_t dwellUntil = 0;
    uint32_t todo = 0, nextStep = 0;
    int waiting = -1, tries = 0;  // the Step whose answer is awaited
    uint32_t waitUntil = 0;
    Settings set;
    Nav nav, was;             // the receiver's own: now, and before the app
    bool modeChanged = false, limitChanged = false;
    Reader reader;
    Model model;
    uint32_t bytes = 0, lines = 0, badLines = 0, refused = 0, unanswered = 0;
    uint32_t lastLineMs = 0, lastByteMs = 0, repeatAt = 0;
    bool reboot = false;      // restarted, and not heard from since
    uint32_t begunMs = 0, firstFixMs = 0;
    Line ring[kLines];
    int head = 0, count = 0;
};
Gps *s = nullptr;
settle_log::SettleLog s_log;
const Fix kNoFix;
const Model kNoModel{};

bool after(uint32_t now, uint32_t t) { return (int32_t)(now - t) >= 0; }

void keep(char kind, const char *text) {
    if (s->count == kLines) {
        s->head = (s->head + 1) % kLines;
        s->count--;
    }
    Line &l = s->ring[(s->head + s->count++) % kLines];
    l.kind  = kind;
    snprintf(l.text, sizeof(l.text), "%s", text);
}

// A binary message, as text for the raw lines.
void keepBinary(char kind, uint8_t cls, uint8_t id, const uint8_t *p, int len) {
    char t[Reader::kLineMax];
    int n = snprintf(t, sizeof(t), "BACE %02X %02X", cls, id);
    for (int i = 0; i < len && n + 4 < (int)sizeof(t); i++) n += snprintf(t + n, sizeof(t) - n, i % 4 ? "%02X" : " %02X", p[i]);
    keep(kind, t);
}

void sendNmea(const char *body) {
    char out[48];
    int n = frameNmea(out, sizeof(out), body);
    if (!n) return;
    uart_write_bytes(kPort, out, n);
    out[n - 2] = 0;
    keep('>', out);
}

void sendBinary(uint8_t id, const uint8_t *p, int len) {
    uint8_t out[kMaxPayload + 10];
    uart_write_bytes(kPort, (const char *)out, frameBinary(out, kClsCfg, id, p, len));
    keepBinary('>', kClsCfg, id, p, len);
}

// ------------------------------------------------------------------ steps ---

void await(Step step, uint32_t now) {
    s->waiting   = step;
    s->waitUntil = now + kAnswerMs;
}

void run(Step step, uint32_t now) {
    char b[48] = "";
    switch (step) {
        case kStepWaas: cmdWaasOnly(b, sizeof(b)); break;
        case kStepSystems: cmdSystems(b, sizeof(b), s->set); break;
        case kStepVersion: snprintf(b, sizeof(b), "PCAS05,3"); break;  // NMEA 4.11: says which system
        case kStepSentences: cmdSentences(b, sizeof(b), s->set); break;
        case kStepRate: cmdRate(b, sizeof(b), s->set.rate); break;
        case kStepMotion: cmdMotion(b, sizeof(b), s->set.motion); break;
        case kStepAskSoftware: snprintf(b, sizeof(b), "PCAS06,0"); break;
        case kStepAskHardware: snprintf(b, sizeof(b), "PCAS06,1"); break;
        case kStepAskChip: snprintf(b, sizeof(b), "PCAS06,6"); break;
        case kStepAskSystems: snprintf(b, sizeof(b), "PCAS06,2"); break;
        case kStepAskSignals: snprintf(b, sizeof(b), "PCAS06,4"); break;
        case kStepGetMode: sendBinary(kIdNavMode, nullptr, 0); return await(step, now);
        case kStepGetLimit: sendBinary(kIdNavLimit, nullptr, 0); return await(step, now);
        case kStepSetMode: sendBinary(kIdNavMode, s->nav.mode, sizeof(s->nav.mode)); return await(step, now);
        case kStepSetLimit: sendBinary(kIdNavLimit, s->nav.limit, sizeof(s->nav.limit)); return await(step, now);
        default: return;
    }
    sendNmea(b);
}

void steps(uint32_t now) {
    if (s->waiting >= 0) {
        if (!after(now, s->waitUntil)) return;
        Step step  = (Step)s->waiting;
        s->waiting = -1;
        if (++s->tries < 3) {
            s->todo |= flag(step);
        } else {
            s->unanswered++;
            s->tries = 0;
            // What it has is not known, so nothing says otherwise.
            if (step == kStepSetMode) s->todo |= flag(kStepGetMode);
            if (step == kStepSetLimit) s->todo |= flag(kStepGetLimit);
            if (step == kStepGetMode) s->nav.hasMode = false;
            if (step == kStepGetLimit) s->nav.hasLimit = false;
        }
    }
    if (!s->todo || !after(now, s->nextStep)) return;
    Step step = (Step)__builtin_ctz(s->todo);
    s->todo &= ~flag(step);
    s->nextStep = now + kGapMs;
    run(step, now);
}

// An answer came: true if it was the awaited one.
bool answered(Step step) {
    if (s->waiting != step) return false;
    s->waiting = -1;
    s->tries   = 0;
    return true;
}

void frame(const Reader &r) {
    keepBinary('<', r.cls(), r.id(), r.payload(), r.length());
    const uint8_t *p = r.payload();
    if (r.cls() == kClsAck && r.length() >= 2 && p[0] == kClsCfg) {
        Step step = p[1] == kIdNavMode ? kStepSetMode : kStepSetLimit;
        if (p[1] != kIdNavMode && p[1] != kIdNavLimit) return;
        if (!answered(step)) return;
        if (r.id() == kIdNack) s->refused++;
        // Read it back either way: what it says now is what counts.
        s->todo |= flag(step == kStepSetMode ? kStepGetMode : kStepGetLimit);
    } else if (r.cls() == kClsCfg && r.id() == kIdNavMode && r.length() == sizeof(s->nav.mode)) {
        answered(kStepGetMode);
        if (s->todo & flag(kStepSetMode)) return;  // changed again meanwhile
        memcpy(s->nav.mode, p, sizeof(s->nav.mode));
        if (!s->nav.hasMode) memcpy(s->was.mode, p, sizeof(s->was.mode));
        s->nav.hasMode = true;
    } else if (r.cls() == kClsCfg && r.id() == kIdNavLimit && r.length() == sizeof(s->nav.limit)) {
        answered(kStepGetLimit);
        if (s->todo & flag(kStepSetLimit)) return;
        memcpy(s->nav.limit, p, sizeof(s->nav.limit));
        if (!s->nav.hasLimit) memcpy(s->was.limit, p, sizeof(s->was.limit));
        s->nav.hasLimit = true;
    }
}

// ----------------------------------------------------------------- search ---

void setBaud(int baud) {
    uart_set_baudrate(kPort, baud);
    uart_flush_input(kPort);
    s->reader.reset();
}

void tryBaud(int at, uint32_t now) {
    s->state      = State::Search;
    s->baudAt     = at;
    s->dwellUntil = now + kDwellMs;
    s->todo       = 0;
    s->waiting    = -1;
    setBaud(kBauds[at]);
    sendNmea("PCAS06,0");  // for one that was told to send nothing
}

// Everything the receiver has to know, from the start or after a restart.
void setUp(uint32_t now) {
    s->state    = State::Run;
    s->silent   = false;
    s->reboot   = false;
    s->todo |= kSetUp | kAskAll;
    if (s->modeChanged) s->todo |= flag(kStepSetMode);
    if (s->limitChanged) s->todo |= flag(kStepSetLimit);
    s->waiting    = -1;
    s->tries      = 0;
    s->nextStep   = now;
    s->repeatAt   = now + kQuietMs;
    s->lastLineMs = now;
    s->model.restart(now, kQuietMs);
}

void found(uint32_t now) {
    if (kBauds[s->baudAt] == kBaud) {
        setUp(now);
        return;
    }
    sendNmea("PCAS01,5");  // 115200
    uart_wait_tx_done(kPort, pdMS_TO_TICKS(100));
    tryBaud(0, now);
}

// ---------------------------------------------------------------- reading ---

void line(bool good, uint32_t now) {
    const char *t = s->reader.line();
    if (!good) {
        s->badLines++;
        if (s->state == State::Run) keep('!', t);
        return;
    }
    s->lines++;
    s->lastLineMs = now;
    if (s->state == State::Search) {
        found(now);
        return;
    }
    if (s->reboot) {  // the settings may be gone: nothing counts until it was told again
        if (now - s->begunMs >= kRestartMs) setUp(now + 100);
        return;
    }
    if (s->model.sentence(t, now) == Model::Ok) keep('<', t);
    if (!s->firstFixMs && s->model.position) s->firstFixMs = max(now - s->begunMs, (uint32_t)1);
}

// `now` once for all of it: it came in since the last loop.
void receive(uint32_t now) {
    uint8_t buf[128];
    int n;
    while ((n = uart_read_bytes(kPort, buf, sizeof(buf), 0)) > 0) {
        s->bytes += n;
        s->lastByteMs = now;
        for (int i = 0; i < n; i++) {
            switch (s->reader.feed(buf[i])) {
                case Reader::Line: line(true, now); break;
                case Reader::BadLine: line(false, now); break;
                case Reader::Frame:
                    if (s->state == State::Run) frame(s->reader);
                    break;
                default: break;
            }
        }
    }
    // The receiver sends each fix's sentences in one go.
    if (s->lastByteMs && now - s->lastByteMs >= 20) s->model.settle(now);
}

void describeNow(char *d, size_t n) {
    if (!s) snprintf(d, n, "off");
    else describe(d, n, s->set);
}

}  // namespace

bool started() { return s != nullptr; }

bool start(const char *&err) {
    stop();
    s = new (std::nothrow) Gps();
    if (!s) {
        err = "not enough memory";
        return false;
    }
    uart_config_t cfg = {};
    cfg.baud_rate     = kBaud;
    cfg.data_bits     = UART_DATA_8_BITS;
    cfg.parity        = UART_PARITY_DISABLE;
    cfg.stop_bits     = UART_STOP_BITS_1;
    cfg.flow_ctrl     = UART_HW_FLOWCTRL_DISABLE;
    cfg.source_clk    = UART_SCLK_XTAL;  // the same at any CPU clock (ADR 0033)
    if (uart_driver_install(kPort, kRxBuffer, 0, 0, nullptr, 0) != ESP_OK) {
        delete s;
        s   = nullptr;
        err = "not enough memory";
        return false;
    }
    if (uart_param_config(kPort, &cfg) != ESP_OK ||
        uart_set_pin(kPort, kTx, kRx, UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE) != ESP_OK) {
        uart_driver_delete(kPort);
        delete s;
        s   = nullptr;
        err = "serial port error";
        return false;
    }
    gpio_pullup_en(kRx);  // reads as idle with no cap
    uint32_t now = millis();
    s->begunMs   = now;
    tryBaud(0, now);
    s_log.baseline("off");
    s_log.changed(now);
    return true;
}

// Waits for the answer to a binary message, at the exit.
static void sendAndWait(Step step) {
    run(step, millis());
    uint32_t t0 = millis();
    while (s->waiting == step && millis() - t0 < 200) {
        receive(millis());
        delay(2);
    }
    s->waiting = -1;
}

void stop() {
    if (!s) return;
    // In the middle of a restart it can't be told anything: until it speaks again.
    for (uint32_t t0 = millis(); s->reboot && millis() - t0 < 1500;) {
        receive(millis());
        delay(2);
    }
    if (s->state == State::Run) {
        // The settings as they were, or as the module's maker lists them. The
        // satellite systems stay limited until the cap loses power.
        s->todo    = 0;
        s->waiting = -1;
        uart_wait_tx_done(kPort, pdMS_TO_TICKS(100));
        Settings def;
        def.gll = def.vtg = def.zda = 1, def.gst = 0;
        s->set = def;
        for (Step step : {kStepSystems, kStepMotion, kStepRate, kStepSentences}) run(step, millis());
        if (s->modeChanged) {
            memcpy(s->nav.mode, s->was.mode, sizeof(s->nav.mode));
            sendAndWait(kStepSetMode);
        }
        if (s->limitChanged) {
            memcpy(s->nav.limit, s->was.limit, sizeof(s->nav.limit));
            sendAndWait(kStepSetLimit);
        }
        uart_wait_tx_done(kPort, pdMS_TO_TICKS(100));
    }
    uart_driver_delete(kPort);
    gpio_reset_pin(kTx);  // inputs with a pull-up, so the receiver's RX rests high
    gpio_reset_pin(kRx);
    delete s;
    s = nullptr;
    s_log.changed(millis());
}

bool set(Key k, int v, const char *&err) {
    if (!s) err = "not started";
    else if (s->state != State::Run) err = "no gps module yet";
    else if (isNav(k)) {
        if (!s->nav.has(k)) {
            err = "the module hasn't said";
            return false;
        }
        Nav n = s->nav;
        n.set(k, v);
        if (n.get(kKeyMinSats) > n.get(kKeyMaxSats)) {
            err = "min_sats over max_sats";
            return false;
        }
        s->nav = n;
        if (k == kKeyFixMode) {
            s->modeChanged = true;
            s->nav.mode[0] = (uint8_t)s->set.motion;  // $PCAS11's, in the same message
            s->todo |= flag(kStepSetMode);
        } else {
            s->limitChanged = true;
            s->todo |= flag(kStepSetLimit);
        }
        return true;
    } else {
        Settings n = s->set;
        put(n, k, v);
        if (!n.gps && !n.galileo) {
            err = "needs gps or galileo";
            return false;
        }
        s->set = n;
        if (k == kKeyGps || k == kKeyGalileo || k == kKeyWaas) s->todo |= flag(kStepWaas) | flag(kStepSystems) | flag(kStepAskSignals);
        else if (k == kKeyRate) s->todo |= flag(kStepRate);
        else if (k == kKeyMotion) s->todo |= flag(kStepMotion) | flag(kStepGetMode);
        else s->todo |= flag(kStepSentences);
        s_log.changed(millis());
        return true;
    }
    return false;
}

bool get(Key k, int &v) {
    if (!s) return false;
    if (isNav(k)) {
        if (!s->nav.has(k)) return false;
        v = s->nav.get(k);
        return true;
    }
    const Settings &c = s->set;
    const int all[] = {c.gps, c.galileo, c.waas, c.rate, c.motion, c.gsv, c.gst, c.vtg, c.gll, c.zda};
    v = all[k];
    return true;
}

bool restart(int kind, const char *&err) {
    if (!s || s->state != State::Run) {
        err = s ? "no gps module yet" : "not started";
        return false;
    }
    char b[16];
    snprintf(b, sizeof(b), "PCAS10,%d", kind);
    sendNmea(b);
    uint32_t now = millis();
    s->reboot    = true;
    s->waiting   = -1;
    s->begunMs   = now;
    s->firstFixMs = 0;
    s->model.restart(now, kRebootMs + kQuietMs);
    return true;
}

const Fix &fix() { return s ? s->model.fix : kNoFix; }
const Model &model() { return s ? s->model : kNoModel; }
int satellites(Sat *out, bool *used) { return s ? s->model.satellites(out, used, millis()) : 0; }

const Line *takeLine() {
    if (!s || !s->count) return nullptr;
    const Line *l = &s->ring[s->head];
    s->head       = (s->head + 1) % kLines;
    s->count--;
    return l;
}

Status status() {
    Status r = {};
    r.state    = "off";
    r.fixAgeMs = UINT32_MAX;
    if (!s) return r;
    uint32_t now = millis();
    r.state      = s->state == State::Run ? "running" : s->silent ? "silent" : "searching";
    r.busy       = s->state == State::Run && (s->reboot || (s->todo & ~kAskAll) || s->waiting >= 0);
    r.held       = s->model.held;
    r.baud       = kBauds[s->baudAt];
    r.bytes      = s->bytes;
    r.lines      = s->lines;
    r.badLines   = s->badLines;
    r.blocked    = s->model.blocked;
    r.refused    = s->refused;
    r.unanswered = s->unanswered;
    if (s->model.fixMs) r.fixAgeMs = now - s->model.fixMs;
    r.firstFixMs   = s->firstFixMs;
    r.sinceStartMs = now - s->begunMs;
    return r;
}

void restore() {
    stop();
    char d[settle_log::kTextMax];
    describeNow(d, sizeof(d));
    if (s_log.flush(d)) events::log("gps", d);
}

void tick() {
    uint32_t now = millis();
    if (s) {
        receive(now);
        if (s->state == State::Search) {
            if (after(now, s->dwellUntil)) {
                if (s->baudAt == kBaudCount - 1) s->silent = true;
                tryBaud((s->baudAt + 1) % kBaudCount, now);
            }
        } else {
            if (s->reboot && now - s->begunMs >= kRebootMs) setUp(now);
            if (!s->reboot) steps(now);
            // Still other systems, though told: again.
            if (after(now, s->repeatAt) && s->model.foreign(now, 1500)) {
                s->repeatAt = now + kRepeatMs;
                s->todo |= flag(kStepWaas) | flag(kStepSystems) | flag(kStepVersion);
            }
            if (!s->reboot && after(now, s->lastLineMs + kSilentMs)) {  // unplugged, or its speed changed
                s->model.restart(now, 0);
                tryBaud(0, now);
            }
        }
    }
    if (!s_log.pending()) return;
    char d[settle_log::kTextMax];
    describeNow(d, sizeof(d));
    if (s_log.due(now, d)) events::log("gps", d);
}

}  // namespace gps_lab
