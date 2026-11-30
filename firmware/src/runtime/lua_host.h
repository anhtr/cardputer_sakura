// Runs Lua apps from the SD card. Core runtime: PROTECTED, see CLAUDE.md.
// To give apps new abilities, add functions in src/runtime/api.cpp instead.
#pragma once
#include <Arduino.h>

#include "memory_policy.h"

struct lua_State;

namespace lua_host {

// Runs /sd/apps/<folder>/main.luac (or main.lua) until it exits, the user
// presses Fn+`, or it errors (an error screen is shown). Then returns.
// `network` is what the app declared (its network.txt); the caller has
// already turned Wi-Fi on or off to match. It sets the memory limit
// (memory_policy::appLimit).
void run(const String &folder, memory_policy::Network network);

// What the running app declared it needs from the network.
memory_policy::Network network();

// Bindings that block in C (network, sleep) call this afterwards so the
// freeze detector does not blame the app for the wait.
void touch();

// Asks the running app to stop after the current callback.
void requestExit();

// Bytes of Lua memory in use / allowed for the running app.
size_t memoryUsed();
size_t memoryLimit();

// The running app's folder name and its C path ("/sd/apps/<folder>").
const String &appFolder();
const String &appDir();

}  // namespace lua_host
