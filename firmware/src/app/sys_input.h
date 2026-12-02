// System input: the one hook called right after every M5Cardputer.update(),
// before anything reads the keyboard: main.cpp's loop() (home screen), the app
// runner in lua_host.cpp, and the system screens (Wi-Fi setup, update prompts,
// app error screen) through ui::pollKey().
//
// It runs screen-off mode, then the G0 bindings, then the low-battery check
// (low_battery.h), and says whether the app or the home screen may read the
// keyboard this loop.
#pragma once

namespace sys_input {

void tick();

// False while the system holds the keyboard (screen off, or the key that
// woke it still down). Check before reading keys.
bool keysForApp();

}  // namespace sys_input
