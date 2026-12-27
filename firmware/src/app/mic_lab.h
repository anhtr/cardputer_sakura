// The microphone for apps (issue #53, ADR 0042): the built-in MEMS microphone
// behind the ES8311 audio codec. Settings, levels, the wave and its spectrum,
// and short recordings that can be played back and erased.
//
// Wiring (M5Stack's Cardputer-Adv schematic): the microphone is on the codec's
// only analog input. I2C 0x18 on G8/G9 (shared with the keyboard and the
// motion sensor), bit clock G41, word clock G43, samples in G46. The 3.5 mm
// port is an output only.
//
// The speaker uses the same two clock pins, so only one of them runs at a
// time: starting the microphone ends the speaker, and playing a clip or a
// beep stops the microphone until it is over.
//
// Nothing listens until start(), and nothing is saved but by record(). Clips
// go to kClips on the SD card, which is outside /files_sakura, so file sync
// never uploads them.
//
// Undo: restore() ends whatever runs, puts the codec's registers back to what
// they were and powers its input down. api::cleanup() calls it.
#pragma once

#include <stddef.h>
#include <stdint.h>

#include "mic_logic.h"

namespace mic_lab {

constexpr const char *kClips = "/mic_clips";
constexpr int kBlock         = 512;  // samples read at a time
constexpr int kMaxList       = 20;   // clips listed, newest first
constexpr float kMaxBoost    = 48;   // dB, for playing

// Turns the microphone on with the default settings. False with `err` ("no
// audio codec", "not enough memory", "i2s: ...").
bool start(const char *&err);
void stop();
// Off and on again with the same settings. Ends a recording (keeps it) or a clip.
bool pause(bool on, const char *&err);

bool set(mic_logic::Key k, double v, const char *&err);
const mic_logic::Settings &settings();

enum State { kOff, kStarting, kListening, kPaused, kRecording, kPlaying };
struct Status {
    State state;
    bool silent;        // every sample is the same: nothing comes from the codec
    uint32_t lost;      // blocks dropped since start(): the app or the SD card was too slow
    uint32_t ms;        // of the recording, or played so far
    uint32_t totalMs;   // of the clip that plays
    uint32_t kb;        // of the recording
    float peak;         // of the recording, dBFS
    uint32_t clipped;   // samples of the recording
    const char *name;   // of the clip recorded or played, "" for none
    const char *error;  // why the last recording or clip ended early, "" otherwise
};
Status status();

// The levels since the last call. False if there were no samples.
struct Level {
    float rms, weighted, peak, offset;
    int lo, hi;
    uint32_t clipped;
};
bool level(Level &out);
// The newest mic_logic::kFft samples, oldest first; nullptr when off or
// before that many came in.
const int16_t *newest();
// Their spectrum (mic_logic::powerSpectrum), worked out once per new block.
const float *spectrum();

// The codec's registers as they are now. Read only.
bool registers(uint8_t addr, uint8_t *buf, size_t n, const char *&err);

// Starts a recording of up to kMaxMs. status().name is the file.
bool record(const char *&err);
// Ends it. `keep` false erases it.
bool endRecording(bool keep, const char *&err);
const mic_logic::Clip *recording();  // so far; nullptr when none runs

struct ClipInfo {
    uint32_t boot, number;
    mic_logic::Clip clip;
};
// Lists the clips, newest first, and returns how many are in the list. `all`
// and `kb` count every clip, also those past kMaxList.
int scan(int &all, uint32_t &kb);
// Clip `index` of that list. clip.rate is 0 if the file can't be read.
bool clip(int index, ClipInfo &out);
// False if there is no such clip or it can't be read.
bool find(const char *name, ClipInfo &out);

bool play(const char *name, float boostDb, const char *&err);
void endPlaying();
bool erase(const char *name, const char *&err);
int eraseAll(const char *&err);  // how many, or -1

// Called before a beep of `ms`: stops the microphone, which tick() starts
// again afterwards. False when the beep has to stay silent, because it would end
// a recording or a clip.
bool beforeBeep(uint32_t ms);

// Once a loop: takes in samples, writes the recording, feeds the speaker.
void tick();
void restore();

}  // namespace mic_lab
