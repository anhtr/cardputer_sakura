// The functions Lua apps can call. Agents MAY add to api.cpp (see CLAUDE.md).
#pragma once

struct lua_State;

namespace api {

// Creates the global tables screen, keys, sound, net, storage, sys, os.
void registerAll(lua_State *L);

// Frees anything an app left behind (screen buffer, sound). Called on exit.
void cleanup();

}  // namespace api
