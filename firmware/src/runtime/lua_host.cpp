#include "lua_host.h"

#include <M5Cardputer.h>
#include <SD.h>
#include <esp_heap_caps.h>

#include "../app/sys_input.h"
#include "../system/boot_guard.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/wifi_setup.h"
#include "api.h"
#include "memory_policy.h"

extern "C" {
#include "lauxlib.h"
#include "lua.h"
#include "lualib.h"
}

namespace lua_host {

namespace {

// Memory limits are in memory_policy.h (not protected).
constexpr uint32_t kFreezeMs   = 3000;        // one callback may not run longer
constexpr uint32_t kFrameMs    = 33;          // on_frame at about 30 fps

size_t s_used          = 0;
size_t s_limit         = 0;
memory_policy::FreeFloor s_floor;
uint32_t s_callStart   = 0;
bool s_exit            = false;
memory_policy::Network s_network = memory_policy::Network::None;
String s_folder, s_dir;

void *allocator(void *, void *ptr, size_t osize, size_t nsize) {
    if (ptr == nullptr) osize = 0;  // osize is a type tag for new blocks
    if (nsize == 0) {
        free(ptr);
        s_used -= osize;
        return nullptr;
    }
    if (nsize > osize && s_used - osize + nsize > s_limit) return nullptr;  // -> "not enough memory"
    // The same when the device itself runs low. Lua first collects its garbage
    // and asks again, so an app only sees an error if it really needs more.
    if (nsize > osize && !s_floor.allows(nsize - osize, [] { return heap_caps_get_free_size(MALLOC_CAP_DEFAULT); }))
        return nullptr;
    void *p = realloc(ptr, nsize);
    if (p) s_used = s_used - osize + nsize;
    return p;
}

void hook(lua_State *L, lua_Debug *) {
    boot_guard::tick();  // a long-running app must not block the update safety net
    if (s_callStart && millis() - s_callStart > kFreezeMs) {
        s_callStart = 0;
        luaL_error(L, "app froze: one call ran longer than %d s", (int)(kFreezeMs / 1000));
    }
}

int messageHandler(lua_State *L) {
    const char *msg = lua_tostring(L, 1);
    if (!msg) msg = luaL_tolstring(L, 1, nullptr);
    luaL_traceback(L, L, msg, 1);
    return 1;
}

int luaPrint(lua_State *L) {
    int n = lua_gettop(L);
    for (int i = 1; i <= n; i++) {
        if (i > 1) Serial.print('\t');
        Serial.print(luaL_tolstring(L, i, nullptr));
        lua_pop(L, 1);
    }
    Serial.println();
    return 0;
}

// Calls the function on top of the stack (below its nargs) in protected mode.
// On error leaves the message in `err` and returns false.
bool pcallTop(lua_State *L, int nargs, String &err) {
    int base = lua_gettop(L) - nargs;
    lua_pushcfunction(L, messageHandler);
    lua_insert(L, base);
    s_callStart = millis();
    int rc      = lua_pcall(L, nargs, 0, base);
    s_callStart = 0;
    lua_remove(L, base);
    if (rc != LUA_OK) {
        err = lua_tostring(L, -1) ? lua_tostring(L, -1) : "unknown error";
        lua_pop(L, 1);
        return false;
    }
    return true;
}

void pushKeyEvent(lua_State *L, const Keyboard_Class::KeysState &ks, char ch) {
    lua_createtable(L, 0, 16);
    if (ch) {
        char s[2] = {ch, 0};
        lua_pushstring(L, s);
        lua_setfield(L, -2, "char");
    }
    auto flag = [&](const char *k, bool v) {
        lua_pushboolean(L, v);
        lua_setfield(L, -2, k);
    };
    flag("enter", ks.enter);
    flag("backspace", ks.backspace);
    flag("delete", ks.del);
    flag("tab", ks.tab);
    flag("space", ks.space);
    flag("up", ks.up);
    flag("down", ks.down);
    flag("left", ks.left);
    flag("right", ks.right);
    flag("fn", ks.fn);
    flag("shift", ks.shift);
    flag("ctrl", ks.ctrl);
    flag("alt", ks.alt);
    flag("opt", ks.opt);
}

// One call into the app: the global function `name` with nothing, a number or
// a key event.
struct Call {
    const char *name;
    int arg;                                // -1: none
    const Keyboard_Class::KeysState *keys;  // null: no key event
    char ch;
};

int runCall(lua_State *L) {
    const Call &c = *(const Call *)lua_touserdata(L, 1);
    if (lua_getglobal(L, c.name) != LUA_TFUNCTION) return 0;
    int nargs = 0;
    if (c.keys) {
        pushKeyEvent(L, *c.keys, c.ch);
        nargs = 1;
    } else if (c.arg >= 0) {
        lua_pushinteger(L, c.arg);
        nargs = 1;
    }
    lua_call(L, nargs, 0);
    return 0;
}

// Makes the call if the app has that function. Returns false only on error.
// Building the arguments is protected too: with no memory left, a Lua
// allocation outside pcall resets the device.
bool callApp(lua_State *L, Call c, String &err) {
    lua_pushcfunction(L, runCall);
    lua_pushlightuserdata(L, &c);
    return pcallTop(L, 1, err);
}

bool callGlobal(lua_State *L, const char *name, String &err, int arg = -1) {
    return callApp(L, {name, arg, nullptr, 0}, err);
}

bool callKey(lua_State *L, const Keyboard_Class::KeysState &ks, char ch, String &err) {
    return callApp(L, {"on_key", -1, &ks, ch}, err);
}

void openLibs(lua_State *L) {
    static const luaL_Reg libs[] = {
        {LUA_GNAME, luaopen_base},          {LUA_LOADLIBNAME, luaopen_package},
        {LUA_COLIBNAME, luaopen_coroutine}, {LUA_TABLIBNAME, luaopen_table},
        {LUA_STRLIBNAME, luaopen_string},   {LUA_MATHLIBNAME, luaopen_math},
        {LUA_UTF8LIBNAME, luaopen_utf8},    {LUA_IOLIBNAME, luaopen_io},
        {nullptr, nullptr},
    };
    for (const luaL_Reg *lib = libs; lib->func; lib++) {
        luaL_requiref(L, lib->name, lib->func, 1);
        lua_pop(L, 1);
    }
    lua_register(L, "print", luaPrint);

    // require("x") looks in the app's own folder, bytecode first.
    lua_getglobal(L, "package");
    lua_pushstring(L, (s_dir + "/?.luac;" + s_dir + "/?.lua").c_str());
    lua_setfield(L, -2, "path");
    lua_pushstring(L, "");
    lua_setfield(L, -2, "cpath");
    lua_pop(L, 1);
}

int setUp(lua_State *L) {
    openLibs(L);
    api::registerAll(L);
    return 0;
}

void showError(const String &err) {
    Serial.printf("[app %s] %s\n", s_folder.c_str(), err.c_str());
    auto &D = M5Cardputer.Display;
    ui::screen("App error: " + s_folder);
    D.setFont(&fonts::Font0);
    D.setTextSize(1);
    D.setTextColor(TFT_ORANGE, TFT_BLACK);
    // Wrap to 39 columns, keep what fits on screen.
    int y = 24, col = 0;
    String line;
    for (size_t i = 0; i <= err.length() && y < D.height() - 18; i++) {
        char c = i < err.length() ? err[i] : '\n';
        if (c == '\t') c = ' ';
        if (c == '\n' || col == 39) {
            D.drawString(line, 4, y);
            y += 9;
            line = "";
            col  = 0;
            if (c == '\n') continue;
        }
        line += c;
        col++;
    }
    ui::begin();  // restore the system font
    ui::footer("Any key: back to launcher");
    delay(300);
    while (!ui::waitForKey(60000)) {
    }
}

}  // namespace

void touch() {
    if (s_callStart) s_callStart = millis();
}
void requestExit() { s_exit = true; }
size_t memoryUsed() { return s_used; }
size_t memoryLimit() { return s_limit; }
const String &appFolder() { return s_folder; }
const String &appDir() { return s_dir; }

memory_policy::Network network() { return s_network; }

void run(const String &folder, memory_policy::Network network) {
    s_folder  = folder;
    s_network = network;
    s_dir    = String(storage::kAppsDir) + "/" + folder;
    s_used   = 0;
    s_exit   = false;
    s_floor.reset();
    size_t free = ESP.getFreeHeap();
    s_limit     = memory_policy::appLimit(free, network);
    if (s_limit == 0) {
        showError("Not enough memory to start an app (" + String(free / 1024) + " KB free).");
        return;
    }

    lua_State *L = lua_newstate(allocator, nullptr);
    if (!L) {
        showError("Could not start Lua.");
        return;
    }
    lua_sethook(L, hook, LUA_MASKCOUNT, 20000);

    M5Cardputer.Display.fillScreen(TFT_BLACK);

    String err;
    lua_pushcfunction(L, setUp);
    bool ok = pcallTop(L, 0, err);
    String path = s_dir + "/main.luac";
    if (!SD.exists(String(storage::kAppsRel) + "/" + folder + "/main.luac")) path = s_dir + "/main.lua";
    if (ok && luaL_loadfilex(L, path.c_str(), "bt") != LUA_OK) {
        ok  = false;
        err = lua_tostring(L, -1);
        lua_pop(L, 1);
    }
    ok = ok && pcallTop(L, 0, err) && callGlobal(L, "on_start", err);

    uint32_t lastMs = millis();
    while (ok && !s_exit) {
        M5Cardputer.update();
        sys_input::tick();
        boot_guard::tick();
        wifi_setup::tick();  // an app that uses Wi-Fi may need a new scan
        auto &kb = M5Cardputer.Keyboard;
        if (sys_input::keysForApp() && kb.isChange() && kb.isPressed()) {
            Keyboard_Class::KeysState ks = kb.keysState();
            if (ks.esc) break;  // Fn+` always leaves the app
            if (ks.word.empty()) {
                ok = callKey(L, ks, 0, err);
            } else {
                for (char c : ks.word)
                    if (!(ok = callKey(L, ks, c, err))) break;
            }
        }
        uint32_t now = millis();
        if (ok && now - lastMs >= kFrameMs) {
            ok     = callGlobal(L, "on_frame", err, (int)(now - lastMs));
            lastMs = now;
        }
        delay(2);
    }

    if (ok) {
        String exitErr;
        callGlobal(L, "on_exit", exitErr);
    }
    lua_close(L);
    api::cleanup();
    if (!ok) showError(err);
}

}  // namespace lua_host
