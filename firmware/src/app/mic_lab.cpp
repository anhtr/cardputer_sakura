#include "mic_lab.h"

#include <M5Unified.h>
#include <SD.h>
#include <driver/gpio.h>
#include <driver/i2s_std.h>
#include <esp_heap_caps.h>

#include <atomic>
#include <new>

#include "../system/storage.h"
#include "events.h"
#include "sakura_files.h"
#include "settle_log.h"

namespace mic_lab {

using namespace mic_logic;

namespace {

constexpr uint8_t kCodec     = 0x18;
constexpr uint32_t kI2cHz    = 100000;  // as M5Unified talks to this chip
constexpr gpio_num_t kBitClk = GPIO_NUM_41, kWordClk = GPIO_NUM_43, kDataIn = GPIO_NUM_46;
constexpr size_t kBlockBytes = kBlock * sizeof(int16_t);

// The driver keeps this many blocks while the app draws or the SD card is
// busy: 512 ms at 16 kHz, 170 ms at 48 kHz, 16 KB.
constexpr int kDmaBlocks = 16;
// Playing uses the buffers below and kPlayBlocks - kLentBlocks more. With the
// speaker's own (about 11 KB) that is what the input gave back, so neither
// takes memory the app may have filled in the meantime.
constexpr int kPlayBlocks = 12, kLentBlocks = 7;

// After power-up the codec sends zeros for a while (about a second, says
// M5Unified), then its filter settles.
constexpr uint32_t kSilentMs = 2000, kSettleMs = 150;

// M5Unified found on another board that this codec only starts to capture
// when its analog circuits are switched on (register 0x0D) while the clock
// runs; before that the write is taken and does nothing. Once per power-up is
// enough. It writes 30, 60 and 90 ms after the clock starts, and so do we.
constexpr uint32_t kArmEveryMs = 30;
constexpr int kArmTimes        = 3;

State s_state = kOff;
Settings s_set;
bool s_codecOn = false;           // powered up by us
bool s_saved   = false;           // s_before holds the registers found
RegValue s_before[kSettingRegs];  // as they were before the app
uint8_t s_volumeBefore = 0;       // the speaker's

i2s_chan_handle_t s_rx = nullptr;
bool s_running    = false;  // s_rx is taking samples
bool s_pinsTaken  = false;  // the speaker has had the clock pins since s_rx was opened
int s_openRate    = 0;
std::atomic<uint32_t> s_overflows{0};  // counted by the driver's interrupt
uint32_t s_lost   = 0;
bool s_silent     = false;
uint32_t s_since  = 0;  // when the codec was started, then when it first sent something
bool s_heard      = false;
uint32_t s_clockAt = 0;  // when the input was switched on
int s_armed        = kArmTimes;

int16_t *s_block = nullptr;  // kBlock samples
int16_t *s_last  = nullptr;  // the newest kFft samples
float *s_power   = nullptr;  // kFft floats: the spectrum
bool s_powerNew  = false;
int s_have       = 0;  // samples in s_last
Meter s_meter;

settle_log::SettleLog s_log;
char s_desc[settle_log::kTextMax] = "";

// The recording, or the clip that plays.
File s_file;
Clip s_clip;
char s_name[32] = "";
const char *s_error = "";
Meter s_recMeter;
uint32_t s_nextNumber = 1;
uint32_t s_recLost    = 0;

// Playing. Blocks go round: read from the card (s_read), given to the speaker
// (s_queued), done with (s_released). The speaker's task calls back for the
// next one, so a slow loop leaves no gap.
int16_t *s_play[kPlayBlocks] = {};
uint16_t s_playLen[kPlayBlocks];
std::atomic<uint32_t> s_read{0}, s_queued{0}, s_released{0};
std::atomic<bool> s_queueing{false}, s_feeding{false};
uint32_t s_playLeft = 0, s_playEnd = 0;
bool s_playEnding = false;  // s_playEnd is set
float s_factor    = 1;
State s_after     = kListening;  // what a clip or a beep goes back to
bool s_beeping    = false;
uint32_t s_beepAt = 0;

struct Listed { uint32_t boot, number; };
Listed s_list[kMaxList];
int s_listed = 0;

// ------------------------------------------------------------------ codec ---

// One register at a time: the datasheet shows no longer read. Asking for two at
// once is most likely why the first version found no codec on the device.
bool rd(uint8_t reg, uint8_t &v) { return M5.In_I2C.readRegister(kCodec, reg, &v, 1, kI2cHz); }
bool wr(uint8_t reg, uint8_t v) { return M5.In_I2C.writeRegister8(kCodec, reg, v, kI2cHz); }

// That it answers is enough: this board has no other chip at that address.
bool codecThere() {
    uint8_t id;
    for (int i = 0; i < 3; i++)
        if (rd(0xFD, id)) return true;
    return false;
}

bool writeSettings() {
    RegValue r[kSettingRegs];
    mic_logic::registers(s_set, r);
    bool ok = true;
    for (auto &x : r) ok = wr(x.reg, x.value) && ok;
    return ok;
}

// The registers our settings live in, as the app found them.
bool saveRegisters() {
    if (s_saved) return true;
    mic_logic::registers(s_set, s_before);  // for the register numbers
    for (auto &x : s_before)
        if (!rd(x.reg, x.value)) return false;
    s_saved = true;
    return true;
}

// As M5Unified's own microphone setup for this board: the codec makes its
// clock from the bit clock (x8 = 256 per sample, at any rate).
bool codecOn() {
    bool ok = wr(0x00, 0x80)     // power up its state machine
              && wr(0x01, 0xBA)  // clock from the bit clock
              && wr(0x02, 0x18)  // x8
              && wr(0x0D, 0x01)  // analog circuits on
              && wr(0x0E, 0x02)  // amplifier and ADC on
              && writeSettings();
    s_codecOn = true;
    return ok;
}

void codecOff() {
    if (!s_codecOn) return;
    bool ok = wr(0x0D, 0xFC);
    ok      = wr(0x0E, 0x6A) && ok;
    s_codecOn = !(wr(0x00, 0x00) && ok);  // tried again by stop() if it failed
}

// ---------------------------------------------------------------- samples ---

bool IRAM_ATTR onOverflow(i2s_chan_handle_t, i2s_event_data_t *, void *) {
    s_overflows.fetch_add(1, std::memory_order_relaxed);
    return false;
}

void pauseInput() {
    if (s_running) i2s_channel_disable(s_rx);
    s_running = false;
}

void closeInput() {
    pauseInput();
    if (!s_rx) return;
    i2s_del_channel(s_rx);
    s_rx = nullptr;
}

bool openInput(const char *&err) {
    closeInput();
    i2s_chan_config_t cc = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_0, I2S_ROLE_MASTER);
    cc.dma_desc_num      = kDmaBlocks;
    cc.dma_frame_num     = kBlock;
    if (i2s_new_channel(&cc, nullptr, &s_rx) != ESP_OK) {
        s_rx = nullptr;
        err  = "i2s: no channel";
        return false;
    }
    i2s_std_config_t c = {
        .clk_cfg  = I2S_STD_CLK_DEFAULT_CONFIG((uint32_t)s_set.rate),
        .slot_cfg = I2S_STD_PHILIPS_SLOT_DEFAULT_CONFIG(I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO),
        .gpio_cfg = {.mclk         = I2S_GPIO_UNUSED,
                     .bclk         = kBitClk,
                     .ws           = kWordClk,
                     .dout         = I2S_GPIO_UNUSED,
                     .din          = kDataIn,
                     .invert_flags = {}},
    };
    i2s_event_callbacks_t cb = {};
    cb.on_recv_q_ovf         = onOverflow;
    if (i2s_channel_init_std_mode(s_rx, &c) != ESP_OK ||
        i2s_channel_register_event_callback(s_rx, &cb, nullptr) != ESP_OK || i2s_channel_enable(s_rx) != ESP_OK) {
        i2s_del_channel(s_rx);  // never enabled if any of these failed
        s_rx = nullptr;
        err  = "i2s: not enough memory";
        return false;
    }
    s_overflows = 0;
    s_running   = true;
    s_pinsTaken = false;
    s_openRate  = s_set.rate;
    s_clockAt   = millis();
    s_armed     = 0;
    return true;
}

// Samples coming in again after pauseInput(), or for the first time.
bool runInput(const char *&err) {
    if (!s_rx || s_pinsTaken || s_openRate != s_set.rate) return openInput(err);
    pauseInput();  // if it still runs: drops what waits there
    s_overflows = 0;
    s_running   = i2s_channel_enable(s_rx) == ESP_OK;
    s_clockAt   = millis();
    s_armed     = 0;
    return s_running || openInput(err);
}

void freeBuffers() {
    free(s_block), free(s_last), free(s_power);
    s_block = s_last = nullptr;
    s_power = nullptr;
}

bool takeBuffers() {
    if (!s_block) s_block = (int16_t *)malloc(kBlockBytes);
    if (!s_last) s_last = (int16_t *)malloc(kFft * sizeof(int16_t));
    if (!s_power) s_power = (float *)malloc(kFft * sizeof(float));
    if (s_block && s_last && s_power) return true;
    freeBuffers();
    return false;
}

void forgetSamples() {
    s_have     = 0;
    s_powerNew = false;
    s_meter.clear();
}

// Codec and input on, with the settings as they are.
bool listen(const char *&err) {
    if (M5.Speaker.isRunning()) s_pinsTaken = true;
    M5.Speaker.end();
    forgetSamples();
    s_heard = s_silent = false;
    if (!codecOn()) {
        codecOff();
        err = "i2c error";
        return false;
    }
    if (!runInput(err)) {
        codecOff();
        return false;
    }
    s_since = millis();
    s_state = kStarting;
    return true;
}

void arm() {
    if (s_armed >= kArmTimes || millis() - s_clockAt < kArmEveryMs * (s_armed + 1)) return;
    s_armed++;
    wr(0x0D, 0x01);
}

// Not listening. The input keeps its memory, so that it can always go on.
void deaf() {
    pauseInput();
    codecOff();
}

// Back to listening after a clip or a beep, or to a pause.
void resume() {
    const char *err = "";
    if (s_after == kPaused) {
        s_state = kPaused;
        if (!s_rx && openInput(err)) pauseInput();  // takes its memory back now, while it is free
    } else if (!listen(err)) {
        s_state = kPaused;
        s_error = err;
    }
}

void changed() {
    describe(s_desc, sizeof(s_desc), s_set);
    s_log.changed(millis());
}

// -------------------------------------------------------------- recording ---

void clipPath(char *out, size_t n, const char *name) { snprintf(out, n, "%s/%s", kClips, name); }

bool ours(const char *name, char *path, size_t n) {
    uint32_t b, k;
    if (!parseName(name, b, k)) return false;
    clipPath(path, n, name);
    return true;
}

void countLost() { s_lost += s_overflows.exchange(0); }

void finishRecording(bool keep, const char *why) {
    if (s_state != kRecording) return;
    s_state     = kListening;
    s_error     = why;
    countLost();
    s_clip.lost = s_lost - s_recLost;
    s_clip.peak = dbByte(s_recMeter.peakDb());
    char path[64];
    clipPath(path, sizeof(path), s_name);
    if (!s_clip.bytes) keep = false;
    bool ok = keep;
    if (keep) {
        uint8_t *h = (uint8_t *)s_power;  // big enough, and worked out again when asked for
        s_powerNew = false;
        writeHeader(s_clip, h);
        ok = s_file.seek(0) && s_file.write(h, kHeader) == kHeader;
        if (!ok && !*s_error) s_error = "sd card: header not written";
    }
    s_file.close();
    if (!keep) {
        if (SD.remove(path)) s_name[0] = 0;
        else if (!*s_error) s_error = "sd card: not erased";
        return;
    }
    char d[settle_log::kTextMax];  // never what was heard
    snprintf(d, sizeof(d), "%.1f s %lu Hz lost %lu", s_clip.ms() / 1000.0f, (unsigned long)s_clip.rate,
             (unsigned long)s_clip.lost);
    events::log("mic_clip", d);
}

void recordBlock() {
    uint32_t most = (uint32_t)((uint64_t)s_clip.rate * 2 * kMaxMs / 1000);
    uint32_t n    = most - s_clip.bytes;
    if (n > kBlockBytes) n = kBlockBytes;
    if (s_file.write((const uint8_t *)s_block, n) != n) {
        finishRecording(true, "sd card full or not writable");
        return;
    }
    Meter m;
    m.add(s_block, n / 2);
    s_recMeter.add(s_block, n / 2);
    int step = s_clip.steps() - 1;
    s_clip.bytes += n;
    // A block can lie across steps of the picture: it counts for each.
    uint8_t p = dbByte(m.peakDb());
    for (int last = s_clip.steps() - 1; step <= last; step++)
        if (p > s_clip.envelope[step]) s_clip.envelope[step] = p;
    if (s_clip.bytes >= most) finishRecording(true, "");
}

void takeBlock() {
    uint32_t now = millis();
    if (s_state == kStarting) {
        if (!s_heard) {
            s_heard = mic_logic::varies(s_block, kBlock);
            if (s_heard) s_since = now;
            else if (now - s_since < kSilentMs) return;
        }
        s_silent = !s_heard && (s_set.gate < 0 || s_block[0] != 0);  // the noise gate sends zeros too
        if (s_heard && now - s_since < kSettleMs) return;
        s_state = kListening;
    } else if (s_silent) {
        s_silent = !mic_logic::varies(s_block, kBlock);
    }
    s_meter.add(s_block, kBlock);
    memmove(s_last, s_last + kBlock, (kFft - kBlock) * sizeof(int16_t));
    memcpy(s_last + kFft - kBlock, s_block, kBlockBytes);
    s_have     = s_have + kBlock > kFft ? kFft : s_have + kBlock;
    s_powerNew = false;
    if (s_state == kRecording) recordBlock();
}

void takeSamples() {
    // At most what the driver can hold, so this ends even if the card is slow.
    for (int i = 0; i < kDmaBlocks && s_running; i++) {
        size_t got = 0;
        // Whole blocks are ready or not: each is one of the driver's buffers.
        if (i2s_channel_read(s_rx, s_block, kBlockBytes, &got, 0) != ESP_OK || got != kBlockBytes) break;
        takeBlock();
    }
    countLost();
}

// ---------------------------------------------------------------- playing ---

// Gives the speaker the next block that was read. Called from the loop and
// from the speaker's task; whoever comes second leaves it to the other.
bool canQueue() { return s_feeding && s_queued != s_read && s_queued - s_released < 2; }
void queueNext() {
    while (canQueue()) {  // again after letting go, for a block that came free just then
        if (s_queueing.exchange(true)) return;
        bool ok = true;
        while (ok && canQueue()) {
            uint32_t k = s_queued % kPlayBlocks;
            // Counted first: the speaker may be done with it before playRaw() returns.
            s_queued++;
            ok = M5.Speaker.playRaw(s_play[k], s_playLen[k], s_clip.rate, false, 1, 0, false);
            if (!ok) s_queued--;
        }
        s_queueing = false;
        if (!ok) return;
    }
}

void onReleased(void *, const void *, uint8_t) {
    s_released++;
    queueNext();
}

bool takePlay() {
    int16_t *power = (int16_t *)s_power;  // four blocks long
    for (int i = 0; i < 4; i++) s_play[i] = power + i * kBlock;
    s_play[4] = s_last, s_play[5] = s_last + kBlock, s_play[6] = s_block;
    bool ok   = true;
    for (int i = kLentBlocks; i < kPlayBlocks; i++) ok = (s_play[i] = (int16_t *)malloc(kBlockBytes)) && ok;
    return ok;
}

void freePlay() {
    for (int i = 0; i < kPlayBlocks; i++) {
        if (i >= kLentBlocks) free(s_play[i]);
        s_play[i] = nullptr;
    }
}

void readAhead() {
    while (s_playLeft && s_read - s_released < (uint32_t)kPlayBlocks) {
        uint32_t k = s_read % kPlayBlocks, n = s_playLeft < kBlockBytes ? s_playLeft : kBlockBytes;
        if (s_file.read((uint8_t *)s_play[k], n) != n) {
            s_error    = "sd card: could not read";
            s_playLeft = 0;
            return;
        }
        for (uint32_t i = 0; i < n / 2; i++) s_play[k][i] = boosted(s_play[k][i], s_factor);
        s_playLen[k] = n / 2;
        s_playLeft -= n;
        s_read++;
        queueNext();
    }
}

void feed() {
    readAhead();
    queueNext();
    if (s_playLeft || s_released != s_read) {
        s_playEnding = false;
        return;
    }
    // The last block is still in the speaker's own buffers for a moment.
    if (!s_playEnding) {
        s_playEnding = true;
        s_playEnd    = millis();
    }
    if (millis() - s_playEnd > 80) endPlaying();
}

}  // namespace

// ----------------------------------------------------------------- public ---

bool start(const char *&err) {
    if (s_state != kOff) return true;
    if (!codecThere()) {
        err = "no audio codec";
        return false;
    }
    s_set = Settings();
    if (!saveRegisters()) {
        err = "i2c error";
        return false;
    }
    // M5Unified 0.2.29 drives this pin high at boot, before it knows the board,
    // and doesn't let go of it on the Cardputer ADV (fixed in its 0.3.1, issue
    // #456). The I2S driver leaves the output on, and every sample reads -1.
    gpio_set_direction(kDataIn, GPIO_MODE_INPUT);
    if (!takeBuffers()) {
        err = "not enough memory";
        return false;
    }
    s_volumeBefore = M5.Speaker.getVolume();
    s_lost         = 0;
    s_error        = "";
    s_name[0]      = 0;
    if (!listen(err)) {
        freeBuffers();
        return false;
    }
    s_log.baseline("off");
    changed();
    return true;
}

void stop() {
    if (s_state == kOff) return;
    finishRecording(true, "");
    s_after   = kPaused;
    s_beeping = false;
    endPlaying();
    closeInput();
    codecOff();
    freeBuffers();
    s_state = kOff;
    s_have  = 0;
    M5.Speaker.setVolume(s_volumeBefore);
    if (s_log.flush(s_desc)) events::log("mic", s_desc);
    events::log("mic", "off");
}

bool pause(bool on, const char *&err) {
    if (s_state == kOff) {
        err = "not started";
        return false;
    }
    s_after = on ? kPaused : kListening;
    if (s_state == kPlaying) {
        endPlaying();
        return true;
    }
    s_beeping = false;
    if (on) {
        finishRecording(true, "");
        deaf();
        forgetSamples();
        s_state = kPaused;
        return true;
    }
    return s_state != kPaused || listen(err);
}

bool set(Key k, double v, const char *&err) {
    if (s_state == kOff) {
        err = "not started";
        return false;
    }
    if (s_state == kRecording) {
        err = "recording";
        return false;
    }
    Settings next = s_set;
    if (!apply(next, k, v)) {
        err = "out of range";
        return false;
    }
    bool rate     = next.rate != s_set.rate;
    Settings prev = s_set;
    s_set         = next;
    // Written when it is next switched on if it is off now.
    if (s_running && !writeSettings()) {
        s_set = prev;
        err   = "i2c error";
        if (!writeSettings()) {  // some may be in, some not
            deaf();
            forgetSamples();
            s_state = kPaused;
            s_error = err;
        }
        return false;
    }
    changed();
    if (!s_running) return true;
    if (rate) {
        forgetSamples();
        if (!runInput(err)) {
            deaf();
            s_state = kPaused;
            return false;
        }
        s_since = millis();
        s_heard = s_silent = false;
        s_state = kStarting;
    }
    return true;
}

const Settings &settings() { return s_set; }

Status status() {
    Status s  = {};
    s.state   = s_state;
    s.silent  = s_silent;
    s.lost    = s_lost;
    s.name    = s_name;
    s.error   = s_error;
    s.peak    = kSilentDb;
    if (s_state == kRecording) {
        s.ms      = s_clip.ms();
        s.kb      = (kHeader + s_clip.bytes) / 1024;
        s.peak    = s_recMeter.peakDb();
        s.clipped = s_recMeter.clipped;
    } else if (s_state == kPlaying) {
        s.totalMs = s_clip.ms();
        uint64_t bytes = (uint64_t)s_released * kBlockBytes;
        if (bytes > s_clip.bytes) bytes = s_clip.bytes;
        s.ms = (uint32_t)(bytes * 500 / s_clip.rate);
    }
    return s;
}

const int16_t *newest() { return s_have >= kFft ? s_last : nullptr; }

const float *spectrum() {
    if (!newest()) return nullptr;
    if (!s_powerNew) {
        powerSpectrum(s_last, s_power);
        s_powerNew = true;
    }
    return s_power;
}

bool level(Level &out) {
    if (!s_meter.n) return false;
    out.rms      = s_meter.rmsDb();
    out.peak     = s_meter.peakDb();
    out.offset   = s_meter.offset();
    out.lo       = s_meter.lo;
    out.hi       = s_meter.hi;
    out.clipped  = s_meter.clipped;
    const float *p = spectrum();
    out.weighted = p && out.rms > kSilentDb ? out.rms + aCorrection(p, s_set.rate) : out.rms;
    s_meter.clear();
    return true;
}

bool registers(uint8_t addr, uint8_t *buf, size_t n, const char *&err) {
    for (size_t i = 0; i < n; i++) {
        if (!rd((uint8_t)(addr + i), buf[i])) {
            err = "i2c error";
            return false;
        }
    }
    return true;
}

bool record(const char *&err) {
    if (s_state != kListening) {
        err = s_state == kOff ? "not started" : s_state == kPaused ? "paused" : s_state == kStarting ? "starting" : "busy";
        return false;
    }
    if (!storage::mounted()) {
        err = "no sd card";
        return false;
    }
    if (!SD.exists(kClips) && !storage::makeDirs(kClips)) {
        err = "sd card error";
        return false;
    }
    char path[64];
    do {  // the number only goes up, so an erased clip's name isn't used again until a restart
        makeName(s_name, sizeof(s_name), (uint32_t)sakura_files::bootNumber(), s_nextNumber++);
        clipPath(path, sizeof(path), s_name);
    } while (SD.exists(path));
    s_file         = SD.open(path, FILE_WRITE);
    s_clip         = Clip();
    s_clip.rate    = s_set.rate;
    s_clip.gain    = (int16_t)((s_set.gain + s_set.scale - 24 + s_set.volume) * 10);
    s_clip.autoGain = s_set.autoGain;
    uint8_t *h     = (uint8_t *)s_power;
    s_powerNew     = false;
    writeHeader(s_clip, h);
    if (!s_file || s_file.write(h, kHeader) != kHeader) {
        if (s_file) s_file.close();
        SD.remove(path);
        s_name[0] = 0;
        err       = "sd card full or not writable";
        return false;
    }
    s_recMeter.clear();
    countLost();  // from before it
    s_recLost = s_lost;
    s_error   = "";
    s_state   = kRecording;
    return true;
}

bool endRecording(bool keep, const char *&err) {
    if (s_state != kRecording) {
        err = "not recording";
        return false;
    }
    finishRecording(keep, "");
    if (*s_error) {
        err = s_error;
        return false;
    }
    return true;
}

const Clip *recording() { return s_state == kRecording ? &s_clip : nullptr; }

int scan(int &all, uint32_t &kb) {
    all = s_listed = 0;
    uint64_t bytes = 0;
    File dir       = storage::mounted() ? SD.open(kClips) : File();
    if (dir && dir.isDirectory()) {
        while (File f = dir.openNextFile()) {
            Listed x;
            if (f.isDirectory() || !parseName(f.name(), x.boot, x.number)) continue;
            all++;
            bytes += f.size();
            // Newest first; the oldest fall off the end.
            int at = s_listed;
            while (at > 0 && (s_list[at - 1].boot < x.boot || (s_list[at - 1].boot == x.boot && s_list[at - 1].number < x.number))) at--;
            if (at >= kMaxList) continue;
            if (s_listed < kMaxList) s_listed++;
            for (int i = s_listed - 1; i > at; i--) s_list[i] = s_list[i - 1];
            s_list[at] = x;
        }
    }
    kb = (uint32_t)((bytes + 1023) / 1024);
    return s_listed;
}

bool find(const char *name, ClipInfo &out) {
    char path[64];
    if (!parseName(name, out.boot, out.number) || !storage::mounted()) return false;
    clipPath(path, sizeof(path), name);
    File f = SD.open(path, FILE_READ);
    if (!f) return false;
    uint8_t *h = (uint8_t *)malloc(kHeader);
    bool ok    = h && f.read(h, kHeader) == kHeader && readHeader(h, f.size(), out.clip);
    free(h);
    f.close();
    return ok;
}

bool clip(int index, ClipInfo &out) {
    if (index < 0 || index >= s_listed) return false;
    char name[32];
    makeName(name, sizeof(name), s_list[index].boot, s_list[index].number);
    if (!find(name, out)) out.clip = Clip();  // still listed, so that it can be erased
    return true;
}

bool play(const char *name, float boostDb, const char *&err) {
    if (s_state == kOff || s_state == kRecording) {
        err = s_state == kOff ? "not started" : "recording";
        return false;
    }
    if (s_state == kPlaying) endPlaying();
    ClipInfo *info = new (std::nothrow) ClipInfo;
    char path[64];
    if (!info || !ours(name, path, sizeof(path)) || !find(name, *info)) {
        delete info;
        err = info ? "no such clip" : "not enough memory";
        return false;
    }
    s_clip = info->clip;
    delete info;
    s_after   = s_state == kPaused && !s_beeping ? kPaused : kListening;
    s_beeping = false;
    closeInput();  // first: its memory is what playing needs
    codecOff();
    forgetSamples();  // their buffers are lent to the player
    bool ok = takePlay();
    if (ok) s_file = SD.open(path, FILE_READ);
    if (!ok || !s_file || !s_file.seek(kHeader)) {
        err = ok ? "sd card: could not read" : "not enough memory";
        if (s_file) s_file.close();
        freePlay();
        resume();
        return false;
    }
    strlcpy(s_name, name, sizeof(s_name));
    s_error    = "";
    s_factor   = powf(10, boostDb / 20);
    s_playLeft = s_clip.bytes;
    s_playEnding = false;
    s_read = s_queued = s_released = 0;
    M5.Speaker.end();  // the callback may only change while it is stopped
    M5.Speaker.setBufferReleaseCallback(nullptr, onReleased);
    s_feeding = true;
    s_state   = kPlaying;
    readAhead();
    if (s_queued) return true;
    err = *s_error ? s_error : "the speaker didn't start";
    endPlaying();
    return false;
}

void endPlaying() {
    if (s_state != kPlaying) return;
    s_feeding = false;
    M5.Speaker.end();  // waits for its task, so no callback runs after this
    M5.Speaker.setBufferReleaseCallback(nullptr, nullptr);
    s_file.close();
    freePlay();
    resume();
}

bool erase(const char *name, const char *&err) {
    char path[64];
    if (s_state == kRecording || s_state == kPlaying) {
        err = "busy";
        return false;
    }
    if (!ours(name, path, sizeof(path)) || !SD.exists(path)) {
        err = "no such clip";
        return false;
    }
    if (SD.remove(path)) return true;
    err = "sd card error";
    return false;
}

int eraseAll(const char *&err) {
    if (s_state == kRecording || s_state == kPlaying) {
        err = "busy";
        return -1;
    }
    int gone = 0, all = 0;
    uint32_t kb;
    // Never while the folder is being listed: a list at a time.
    while (scan(all, kb) > 0) {
        int before = gone;
        for (int i = 0; i < s_listed; i++) {
            char name[32], path[64];
            makeName(name, sizeof(name), s_list[i].boot, s_list[i].number);
            clipPath(path, sizeof(path), name);
            if (SD.remove(path)) gone++;
        }
        if (gone == before) {
            err = "sd card error";
            return -1;
        }
    }
    return gone;
}

bool beforeBeep(uint32_t ms) {
    if (s_state == kRecording || s_state == kPlaying) return false;
    if (s_state == kOff) return true;
    s_pinsTaken = true;
    if (s_state == kPaused && !s_beeping) return true;
    uint32_t end = millis() + ms + 60;  // the tone, and what is left in the speaker's buffers
    // Beeps can overlap: the one that ends last counts.
    if (!s_beeping || (int32_t)(end - s_beepAt) > 0) s_beepAt = end;
    if (!s_beeping) {
        deaf();
        forgetSamples();
        s_after   = kListening;
        s_state   = kPaused;
        s_beeping = true;
    }
    return true;
}

void tick() {
    if (s_state == kOff) return;
    if (s_running) {
        arm();
        takeSamples();
    }
    if (s_state == kPlaying) feed();
    if (s_beeping && (int32_t)(millis() - s_beepAt) >= 0) {
        s_beeping = false;
        resume();
    }
    if (s_log.pending() && s_log.due(millis(), s_desc)) events::log("mic", s_desc);
}

void restore() {
    stop();
    if (!s_saved) return;
    for (auto &x : s_before) wr(x.reg, x.value);
    s_saved = false;
}

}  // namespace mic_lab
