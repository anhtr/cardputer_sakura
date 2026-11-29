/*
 * Minimal Lua compiler for the build machine (CI).
 *
 *   luac_min input.lua output.luac
 *
 * Compiles one Lua file to bytecode with the same settings as the firmware
 * (LUA_32BITS), so the Cardputer can load it directly. A syntax error exits
 * with status 1 and prints "file:line: message", which fails the CI build
 * before a broken app can reach the device.
 *
 * Build: cc -O2 -DLUA_32BITS=1 -Ifirmware/lib/lua/src tools/luac_min.c firmware/lib/lua/src/l*.c -lm
 * Debug info is kept on purpose so on-device errors show line numbers.
 */
#include <stdio.h>
#include <stdlib.h>

#include "lauxlib.h"
#include "lua.h"

static int writer(lua_State *L, const void *p, size_t sz, void *ud) {
    (void)L;
    return fwrite(p, 1, sz, (FILE *)ud) != sz;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s input.lua output.luac\n", argv[0]);
        return 2;
    }
    lua_State *L = luaL_newstate();
    if (!L) return 3;
    if (luaL_loadfilex(L, argv[1], "t") != LUA_OK) {
        fprintf(stderr, "%s\n", lua_tostring(L, -1));
        lua_close(L);
        return 1;
    }
    FILE *out = fopen(argv[2], "wb");
    if (!out) {
        perror(argv[2]);
        lua_close(L);
        return 3;
    }
    int err = lua_dump(L, writer, out, 0);
    err |= fclose(out);
    lua_close(L);
    if (err) {
        fprintf(stderr, "failed writing %s\n", argv[2]);
        return 3;
    }
    return 0;
}
