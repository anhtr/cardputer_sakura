// Memory report (issue #11, ADR 0020): measures what Wi-Fi, HTTPS, Lua apps
// and the system cost in RAM, step by step, and writes the numbers to
//   /files_sakura/logs/memory/memreport_<boot>.csv   (a new file every run)
// Run only from Settings > Memory report, never at boot.
//
// All numbers are about the internal heap (MALLOC_CAP_INTERNAL), the one the
// firmware and Lua apps share (there is no PSRAM).
#pragma once
#include <Arduino.h>

namespace memreport {

// The three numbers the battery log records each minute (issue #12).
struct Quick {
    uint32_t free;     // free right now
    uint32_t minBoot;  // lowest since boot (lowest since the report's step
                       // started while a report runs: the heap keeps one minimum)
    uint32_t largest;  // largest free block: low next to `free` means fragmented
};
Quick quick();

// Runs the whole report: shows progress, runs the steps and apps/memtest,
// writes the file and shows a summary until a key is pressed. Blocks, like
// the other Settings items. Fn+` stops it between steps.
void run();

}  // namespace memreport
