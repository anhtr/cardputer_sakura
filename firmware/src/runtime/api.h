// The functions Lua apps can call. Agents MAY add to api.cpp (see CLAUDE.md).
#pragma once
#include <Arduino.h>

struct lua_State;

namespace api {

// Creates the global tables screen, keys, sound, net, storage, sys, os.
void registerAll(lua_State *L);

// One HTTP(S) GET, exactly as net.get does it (TLS checked with the built-in
// root store, redirects, 10 s timeout). Fills `body` with up to `max` bytes;
// `overflow` is set if the response was larger. Returns the HTTP status, or
// an HTTPClient error code (<= 0; HTTPClient::errorToString names it). Does
// not check Wi-Fi or what the app declared: net.get does that. Also used by
// the memory report (app/memreport.cpp), so it measures what apps pay.
int httpGet(const String &url, size_t max, String &body, bool &overflow);

// Frees anything an app left behind (screen buffer, sound). Called on exit.
void cleanup();

// Once a loop (from sys_input::tick): writes event log rows that wait for
// something to settle, such as `led_off` (ADR 0030).
void tick();

// Puts the running app's frame back on the screen after the system drew over
// it (the low-battery warning), if the app draws to a buffer
// (screen.buffered(true)). Returns false if there is none to put back.
bool repaint();

}  // namespace api
