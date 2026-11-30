// The G0 button (GPIO0, next to the power switch), after boot.
//
//   Single click   screen on/off (screen_power.h), nothing else changes  #5
//   Double click   screenshot                                            #23 (todo)
//   Hold           quick menu                                            #24 (todo)
//   Hold + key     system shortcuts                                      #25 (todo)
//
// tick() runs right after every M5Cardputer.update() in the two long-running
// loops: main.cpp's loop() (home screen) and the app runner in lua_host.cpp.
// System screens (Wi-Fi setup, update prompts) don't call it.
//
// A single click is only known about 0.3 s after release, once M5Unified has
// ruled out a double click. Holding G0 at power-on is the chip's download mode,
// not something this sees.
#pragma once

namespace g0_button {

void tick();

}  // namespace g0_button
