// The GPS receiver for apps (ADR 0039): an AT6668 (module ATGM336H-6N) on
// M5Stack's Cap LoRa-1262, plugged into the Cardputer ADV's 14-pin header.
//
//   G13   to the receiver (its RX), G15 from it (its TX): UART 1, 115200 baud
//
// Nothing else uses these pins, and nothing of the SD card's or the LoRa
// radio's bus is touched. The receiver has its own antenna inside the cap. It
// runs whenever the cap has power; this firmware talks to it for a few seconds
// at startup (limitAtStart()), and between start() and stop().
//
// Kept inside the US rules (gps_logic::allowed): of the systems the receiver
// knows, only GPS, Galileo and WAAS are switched on, no app can send it a
// command of its own, and a position made with any other satellite is held back.
//
// Never written to the receiver's own memory: a power-off undoes everything.
// With the option in gps_assist.h on, it also gets orbit data (ADR 0040), which
// goes stale by itself.
// restore() puts back what it can, but leaves the other systems off.
#pragma once

#include <stdint.h>

#include "gps_logic.h"

namespace gps_lab {

// Tells a plugged-in receiver, once, to use only the allowed systems, and checks
// that it does: app_setup() calls this, tick() does the work in the background and
// closes the line again. Listens first: with nothing on G15 that talks like a
// receiver, G13 is never driven, and it ends after 13 s. The event log gets
// a `gps_limit` row when there was a receiver.
void limitAtStart();

// Opens the serial line and starts looking for the receiver, which takes up to a
// second or so (tick() does it). False with `err` if there is no memory for it.
bool start(const char *&err);
void stop();
bool started();

// Changes one setting; status().busy until the receiver was told.
bool set(gps_logic::Key k, int v, const char *&err);
// False if the receiver hasn't said its value (the ones it keeps, isNav()).
bool get(gps_logic::Key k, int &v);

// 0 hot, 1 warm (forgets the satellites' orbits), 2 cold (forgets everything but
// its settings).
bool restart(int kind, const char *&err);

const gps_logic::Fix &fix();
int satellites(gps_logic::Sat *out, bool *used);

struct Line {
    char text[gps_logic::Reader::kLineMax];
    char kind;  // '<' received, '!' damaged (only what it was), '>' sent; '?' inside only
};
// The oldest raw line not taken yet (the last kLines are kept), or null. Those
// with a position come once it is known whose satellites it is from. Valid
// until the next call of anything here.
constexpr int kLines = 20;
const Line *takeLine();

struct Status {
    const char *state;  // "off", "searching", "silent" (nothing answers), "running"
    bool busy;          // settings still on their way
    bool held;          // the position is held back: made with satellites not allowed
    int baud;
    uint32_t bytes, lines, badLines, blocked, refused, unanswered;
    uint32_t fixAgeMs;      // since the last fix report; UINT32_MAX = none yet
    uint32_t firstFixMs;    // from start() or restart() until it had a fix; 0 = not yet
    uint32_t sinceStartMs;  // since start() or restart()
    // Orbit data given to it since then (gps_assist.h), how much of it the
    // receiver confirmed, and why none ("" if some, or if the option is off).
    int orbitsSent, orbitsTaken;
    const char *assistWhy;
};
Status status();
// What the receiver says about itself; empty strings until it has.
const gps_logic::Model &model();

// At the app's exit.
void restore();
// Once a loop: takes in what the receiver sent, sends it what is due.
void tick();

}  // namespace gps_lab
