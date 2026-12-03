// CPU clock and light sleep for apps (issue #51, ADR 0033): to measure what a
// slower clock or sleeping between frames does to drain, temperature and speed.
//
// The firmware runs at 240 MHz. setFreq() changes the clock with Arduino's
// setCpuFrequencyMhz(); restore() puts 240 MHz back. api::cleanup() calls
// restore() first thing when the app exits, so the updater, app sync and Wi-Fi
// (which only run outside apps) always see 240 MHz.
//
// Below 80 MHz the CPU runs from the 40 MHz crystal and the APB bus clock
// follows it down: the screen's SPI clock, the backlight PWM frequency and
// other bus-clocked peripherals slow by the same factor. Arduino's SPI (the SD
// card) adjusts its divider; M5GFX (the screen) and the LEDC (backlight) don't.
// Wi-Fi needs at least 80 MHz, so lower clocks are refused while it is on.
#pragma once

#include <stdint.h>

namespace cpu_lab {

constexpr uint32_t kDefaultMhz  = 240;
constexpr uint32_t kMaxSleepMs  = 1000;

// Sets the CPU clock. False with `err` if the chip can't run at `mhz` or
// Wi-Fi is on and `mhz` is below 80; the clock is then unchanged.
bool setFreq(uint32_t mhz, const char *&err);

uint32_t freqMhz();  // now
uint32_t apbHz();    // the bus clock now (80 MHz unless the CPU is below 80)
uint32_t xtalMhz();
// The clocks the chip accepts, highest first, e.g. "240, 160, 80, 40, 20, 10,
// 8, 5, 4, 2, 1 MHz" (from the Arduino core).
const char *supported();

// Timed light sleep: the CPU stops and peripheral clocks are gated for `ms`
// (1..kMaxSleepMs), then everything carries on. False with `err` if Wi-Fi is
// on or the chip refused. `sleptUs` is the time that really passed.
bool lightSleep(uint32_t ms, uint32_t &sleptUs, const char *&err);

// Back to 240 MHz if the app changed it; logs the change.
void restore();

// Once a loop: logs a `cpu` event once a change settles (settle_log.h).
void tick();

}  // namespace cpu_lab
