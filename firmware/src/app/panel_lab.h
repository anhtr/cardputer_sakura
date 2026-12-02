// Low-level control of the ST7789 panel for apps (issue #37, ADR 0032): the
// panel's own modes and timing, the SPI clock that feeds it, what it reports
// back, and a hardware reset.
//
// Every change is undone by restore(), which pulls the panel's reset pin
// (G33) and sets it up again the way M5GFX did at boot (16-bit color,
// rotation, the board's inversion, 40 MHz). api::cleanup() calls it when the
// app exits, so a bad setting can't outlive the app.
#pragma once

#include <stdint.h>

namespace panel_lab {

void sleep(bool on);      // SLPIN / SLPOUT, keeping the panel's 120 ms rule
void display(bool on);    // DISPON / DISPOFF
void idle(bool on);       // IDMON / IDMOFF (8 colors)
void invert(bool on);     // on top of the board's own inversion
void colorDepth(int bits);  // 16 or 18
void gamma(int curve);    // GAMSET 1..4
void partial(bool on);    // PTLON (middle half of the screen) / NORON
void frameRate(int rtna);  // FRCTRL2, 0 (119 Hz) .. 31 (39 Hz); 15 = 60 Hz
void porch(int back, int front);  // PORCTRL, 1..127 each; 12 at power-on
// Write clock, 1 Hz .. 80 MHz; returns what the SPI divider really gives.
uint32_t spiClock(uint32_t hz);

// RDDST (09h): the 32-bit display status, first byte in the top bits.
uint32_t status();
// Frames per second, timed from the panel's scanline (GSCAN, 45h) over about
// 0.1 s; 0 if the scanline doesn't move (asleep, display off, no answer).
float refreshHz();

// Hardware reset and M5GFX's setup, now.
void reset();
// reset() if anything was changed since the last one.
void restore();

// Once a loop: logs `panel_timing` once a timing change settles.
void tick();

}  // namespace panel_lab
