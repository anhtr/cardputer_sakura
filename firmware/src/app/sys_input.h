// System input: the one hook the main loops call right after
// M5Cardputer.update(), before anything reads the keyboard. That's main.cpp's
// loop() (home screen) and the app runner in lua_host.cpp; system screens
// (Wi-Fi setup, update prompts) don't call it.
//
// It runs screen-off mode, then the G0 bindings, and says whether the app or
// the home screen may read the keyboard this loop.
#pragma once

namespace sys_input {

void tick();

// False while the system holds the keyboard (screen off, or the key that
// woke it still down). Check before reading keys.
bool keysForApp();

}  // namespace sys_input
