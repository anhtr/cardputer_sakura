// Runs a Lua script like tools/lua_run.c, with a radio: the espnow.* functions of
// the firmware on a made-up air, and yellow displays that run the real
// companions/yellow_display/src/node.h. For tests/test_espnowlab_app.py.
//
// The script gets `air`: air.node() adds a display and returns its number;
// air.set(n, {loss=, rssi=, on=, leak=}) says how it is reached; air.step(ms) lets
// time pass; air.millis(); air.info(n) what the display knows; air.press(n);
// air.stranger(data) a message from some other device; air.refuse(text) makes
// start() fail.
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <memory>
#include <queue>
#include <string>
#include <vector>

#include "../../companions/yellow_display/src/node.h"
#include "../../firmware/src/app/espnow_logic.h"
extern "C" {
#include "lauxlib.h"
#include "lua.h"
#include "lualib.h"
}

using namespace espnow_logic;

namespace {

uint64_t now_us = 5000000;
uint32_t rnd    = 7;
bool chance(int percent) {
    rnd = rnd * 1103515245u + 12345u;
    return (int)((rnd >> 8) % 100) < percent;
}

struct Event {
    uint64_t at;
    uint64_t order;
    std::function<void()> go;
    bool operator<(const Event &o) const { return at != o.at ? at > o.at : order > o.order; }
};
std::priority_queue<Event> events;
uint64_t orders = 0, quiet_at = 0;  // when the air is free again
void later(uint64_t at, std::function<void()> go) { events.push({at, orders++, std::move(go)}); }

double mbits(int code) {
    for (const Rate &r : kRates)
        if (r.code == code) return atof(r.name);
    abort();  // a speed that does not exist
}
uint64_t airtime(size_t len, int code) { return (uint64_t)((code <= 7 ? 192 : 30) + (len + 45) * 8 / mbits(code)); }

struct Display;
// The Cardputer's end.
struct {
    bool on = false, bursting = false;
    int channel = 1;
    uint8_t addr[6] = {0x34, 0x85, 0x18, 0xAA, 0xBB, 0xCC};
    uint32_t sent = 0, acked = 0, failed = 0, received = 0, dropped = 0;
    uint32_t bSent = 0, bAcked = 0, bUs = 0;
    uint64_t bEnd = 0, bStart = 0;
    std::vector<uint8_t> bMsg;
    size_t bHead = 0;
    bool bAll = false;
    uint8_t bTo[6];
    int bRate = 0;
    std::vector<uint8_t> mem = std::vector<uint8_t>(kInboxCap);
    Inbox inbox;
    std::string refuse;
} me;

std::vector<std::unique_ptr<Display>> displays;

// Puts a message on the air. `arrives` for each end that could hear it says
// whether it did; `done(ok)` when the sender is through.
void transmit(size_t len, int code, bool all, std::function<bool()> deliver, std::function<void(bool)> done, int tries = 0) {
    uint64_t start = std::max(now_us, quiet_at) + 60 + tries * 40;
    uint64_t end   = start + airtime(len, code);
    quiet_at       = end + (all ? 0 : 60);
    later(end, [=] {
        bool ok = deliver();
        if (ok || all || tries >= 6) done(ok || all);
        else transmit(len, code, all, deliver, done, tries + 1);
    });
}

void toCardputer(const uint8_t *from, bool all, int rssi, int code, const std::vector<uint8_t> &data) {
    Meta m{};
    memcpy(m.from, from, 6);
    m.toAll   = all;
    m.rssi    = (int8_t)rssi;
    m.noise   = -95;
    m.rate    = (int8_t)rateOfReceived(code >= 0x10, code, code & 15);
    m.channel = (uint8_t)me.channel;
    m.us      = (uint32_t)now_us;
    m.len     = (uint16_t)data.size();
    me.received++;
    if (!me.inbox.push(m, data.data())) me.dropped++;
}

struct Display : lab::Radio {
    lab::Node node{*this};
    uint8_t addr[6];
    int channel = 1, rssi = -50, loss = 0, leak = 0;
    size_t most = 1470;
    bool on     = true;
    bool reachable() const {
        int away = abs(channel - me.channel);
        return on && me.on && (away == 0 || (away == 1 && chance(leak))) && !chance(loss);
    }
    void send(const uint8_t *to, const uint8_t *data, size_t len, uint8_t rate) override {
        std::vector<uint8_t> copy(data, data + len);
        bool all = !to;
        if (to && memcmp(to, me.addr, 6)) abort();  // only ever to who asked
        transmit(len, rate, all, [=] {
            if (!reachable()) return false;
            toCardputer(addr, all, rssi, rate, copy);
            return true;
        }, [](bool) {});
    }
    void setChannel(int c) override {
        if (c < 1 || c > 11) abort();
        channel = c;
    }
    uint32_t micros() override { return (uint32_t)now_us; }
    size_t longest() override { return most; }
};

void sendFromCardputer(const uint8_t *to, bool all, std::vector<uint8_t> data, int rateAt, std::function<void(bool)> done) {
    int code = kRates[rateAt].code;
    std::vector<uint8_t> dest(to, to + 6);
    transmit(data.size(), code, all, [=] {
        bool any = false;
        for (auto &d : displays) {
            Display *x = d.get();
            if ((!all && memcmp(x->addr, dest.data(), 6)) || !x->reachable()) continue;
            any = true;
            uint64_t came = now_us;
            later(now_us + 250, [=] {
                lab::Rx rx{};
                memcpy(rx.from, me.addr, 6);
                rx.rssi  = (int8_t)(x->rssi - 4);
                rx.noise = -92;
                rx.rate  = (uint8_t)code;
                rx.us    = (uint32_t)came;
                rx.data  = data.data();
                rx.len   = data.size();
                x->node.receive(rx, (uint32_t)(now_us / 1000));
            });
        }
        return any;
    }, done);
}

void burstNext() {
    if (!me.bursting) return;
    if (now_us >= me.bEnd) {
        me.bursting = false;
        me.bUs      = (uint32_t)(now_us - me.bStart);
        return;
    }
    numberBurst(me.bMsg.data(), me.bHead, (uint16_t)me.bSent);
    me.bSent++;
    me.sent++;
    sendFromCardputer(me.bTo, me.bAll, me.bMsg, me.bRate, [](bool ok) {
        ok ? me.acked++ : me.failed++;
        if (ok) me.bAcked++;
        burstNext();
    });
}

void step(uint64_t us) {
    uint64_t end = now_us + us;
    while (true) {
        uint64_t next = std::min(end, now_us + 5000);
        while (!events.empty() && events.top().at <= next) {
            Event e = events.top();
            events.pop();
            now_us = std::max(now_us, e.at);
            e.go();
        }
        now_us = next;
        for (auto &d : displays)
            if (d->on) d->node.tick((uint32_t)(now_us / 1000));
        if (now_us >= end) return;
    }
}

int err(lua_State *L, const char *e) {
    lua_pushnil(L);
    lua_pushstring(L, e);
    return 2;
}
int yes(lua_State *L) {
    lua_pushboolean(L, 1);
    return 1;
}
int rateArg(lua_State *L, int i) {
    int k = rateByName(luaL_optstring(L, i, "1"));
    if (k < 0) luaL_argerror(L, i, "no such rate");
    return k;
}
bool addrArg(lua_State *L, int i, uint8_t *a) {
    if (lua_isnoneornil(L, i)) return false;
    if (!parseAddr(luaL_checkstring(L, i), a)) luaL_argerror(L, i, "an address");
    return true;
}
uint32_t inFlight() { return me.sent - me.acked - me.failed; }

int nowStart(lua_State *L) {
    lua_Integer c = luaL_checkinteger(L, 1);
    if (!me.refuse.empty()) return err(L, me.refuse.c_str());
    if (c < 1 || c > 11) return err(L, "out of range");
    me.on = true;
    me.channel = (int)c;
    me.inbox.use(me.mem.data(), me.mem.size());
    return yes(L);
}
int nowStop(lua_State *) { me.on = false; return 0; }
int nowChannel(lua_State *L) {
    lua_Integer c = luaL_checkinteger(L, 1);
    if (c < 1 || c > 11) return err(L, "out of range");
    if (me.bursting || inFlight()) return err(L, "busy");
    me.channel = (int)c;
    return yes(L);
}
int peerRate[2] = {0, 0};  // changing it needs a free radio, as on the device
int nowSend(lua_State *L) {
    uint8_t a[6] = {};
    bool one = addrArg(L, 1, a);
    size_t n;
    const char *d = luaL_checklstring(L, 2, &n);
    if (n < 1 || n > kMaxData) return luaL_argerror(L, 2, "1 to 1470 bytes");
    int r = rateArg(L, 3);
    if (!me.on) return err(L, "not started");
    if (me.bursting || inFlight() >= 4) return err(L, "busy");
    if (peerRate[one] != r) {
        if (inFlight()) return err(L, "busy");
        peerRate[one] = r;
    }
    me.sent++;
    sendFromCardputer(a, !one, std::vector<uint8_t>(d, d + n), r, [](bool ok) { ok ? me.acked++ : me.failed++; });
    lua_pushinteger(L, (lua_Integer)(int32_t)now_us);
    return 1;
}
int nowMessage(lua_State *L) {
    if (!me.on || me.inbox.next() < 0) return 0;
    std::vector<uint8_t> d((size_t)me.inbox.next());
    Meta m;
    me.inbox.pop(m, d.data());
    lua_pushlstring(L, (const char *)d.data(), d.size());
    lua_newtable(L);
    char from[18];
    formatAddr(m.from, from);
    lua_pushstring(L, from), lua_setfield(L, -2, "from");
    lua_pushboolean(L, m.toAll), lua_setfield(L, -2, "to_all");
    lua_pushinteger(L, m.rssi), lua_setfield(L, -2, "rssi");
    lua_pushinteger(L, m.noise), lua_setfield(L, -2, "noise");
    if (m.rate >= 0) lua_pushstring(L, kRates[m.rate].name), lua_setfield(L, -2, "rate");
    lua_pushinteger(L, m.channel), lua_setfield(L, -2, "channel");
    lua_pushinteger(L, (lua_Integer)(int32_t)m.us), lua_setfield(L, -2, "us");
    return 2;
}
int nowBurst(lua_State *L) {
    uint8_t a[6] = {};
    bool one = addrArg(L, 1, a);
    size_t n;
    const char *head = luaL_checklstring(L, 2, &n);
    lua_Integer bytes = luaL_checkinteger(L, 3), ms = luaL_checkinteger(L, 4);
    if (n > 32 || bytes < (lua_Integer)n + 2 || bytes > (lua_Integer)kMaxData || ms < 1 || ms > 3000) return luaL_error(L, "burst: bad argument");
    int r = rateArg(L, 5);
    if (!me.on) return err(L, "not started");
    if (me.bursting || inFlight()) return err(L, "busy");
    peerRate[one] = r;
    me.bAll = !one, me.bRate = r, me.bHead = n;
    memcpy(me.bTo, a, 6);
    me.bMsg.assign((size_t)bytes, 0);
    fillBurst(me.bMsg.data(), (size_t)bytes, (const uint8_t *)head, n);
    me.bSent = me.bAcked = me.bUs = 0;
    me.bStart = now_us, me.bEnd = now_us + (uint64_t)ms * 1000;
    me.bursting = true;
    burstNext();
    return yes(L);
}
int nowStatus(lua_State *L) {
    lua_newtable(L);
    lua_pushboolean(L, me.on), lua_setfield(L, -2, "on");
    if (!me.on) return 1;
    lua_pushboolean(L, me.bursting), lua_setfield(L, -2, "bursting");
    char a[18];
    formatAddr(me.addr, a);
    lua_pushstring(L, a), lua_setfield(L, -2, "address");
    const std::pair<const char *, uint32_t> nums[] = {{"channel", me.channel}, {"version", 2}, {"max", 1470},
        {"sent", me.sent}, {"acked", me.acked}, {"failed", me.failed}, {"received", me.received}, {"dropped", me.dropped},
        {"burst_sent", me.bSent}, {"burst_acked", me.bAcked}, {"burst_us", me.bUs}};
    for (auto &x : nums) lua_pushinteger(L, (lua_Integer)x.second), lua_setfield(L, -2, x.first);
    return 1;
}

Display &displayArg(lua_State *L) {
    lua_Integer n = luaL_checkinteger(L, 1);
    if (n < 1 || n > (lua_Integer)displays.size()) luaL_argerror(L, 1, "no such display");
    return *displays[(size_t)n - 1];
}
int airNode(lua_State *L) {
    auto d = std::make_unique<Display>();
    const uint8_t a[6] = {0x94, 0xE6, 0x86, 0x10, 0x3A, (uint8_t)(0x7C + displays.size())};
    memcpy(d->addr, a, 6);
    d->node.begin((uint32_t)(now_us / 1000));
    displays.push_back(std::move(d));
    lua_pushinteger(L, (lua_Integer)displays.size());
    return 1;
}
int airSet(lua_State *L) {
    Display &d = displayArg(L);
    auto num = [&](const char *k, int &v) { if (lua_getfield(L, 2, k) != LUA_TNIL) v = (int)lua_tointeger(L, -1); lua_pop(L, 1); };
    num("loss", d.loss), num("rssi", d.rssi), num("leak", d.leak);
    int most = (int)d.most;
    num("max", most);
    d.most = (size_t)most;
    if (lua_getfield(L, 2, "on") != LUA_TNIL) d.on = lua_toboolean(L, -1);
    return 0;
}
int airInfo(lua_State *L) {
    Display &d = displayArg(L);
    lua_newtable(L);
    lua_pushboolean(L, d.node.linked), lua_setfield(L, -2, "linked");
    lua_pushinteger(L, d.node.channel), lua_setfield(L, -2, "channel");
    lua_pushinteger(L, d.node.pings), lua_setfield(L, -2, "pings");
    lua_pushinteger(L, d.node.texts), lua_setfield(L, -2, "texts");
    lua_pushinteger(L, d.node.burstCount), lua_setfield(L, -2, "burst");
    lua_pushstring(L, d.node.text), lua_setfield(L, -2, "text");
    return 1;
}
int airPress(lua_State *L) { displayArg(L).node.press(); return 0; }
int airStep(lua_State *L) { step((uint64_t)luaL_checkinteger(L, 1) * 1000); return 0; }
int airMillis(lua_State *L) { lua_pushinteger(L, (lua_Integer)(now_us / 1000)); return 1; }
int airStranger(lua_State *L) {
    size_t n;
    const char *d = luaL_checklstring(L, 1, &n);
    const uint8_t from[6] = {1, 2, 3, 4, 5, 6};
    toCardputer(from, true, -80, 0, std::vector<uint8_t>(d, d + n));
    return 0;
}
int airRefuse(lua_State *L) { me.refuse = luaL_optstring(L, 1, ""); return 0; }
int airReset(lua_State *) {
    displays.clear();
    events = {};
    me.on = me.bursting = false;
    me.sent = me.acked = me.failed = me.received = me.dropped = 0;
    me.refuse.clear();
    peerRate[0] = peerRate[1] = 0;
    quiet_at = 0;
    return 0;
}

int traceback(lua_State *L) {
    luaL_traceback(L, L, lua_tostring(L, 1), 1);
    return 1;
}

}  // namespace

#ifndef EXTRA
#define EXTRA(L)
#endif

int main(int argc, char **argv) {
    lua_State *L = luaL_newstate();
    luaL_openlibs(L);
    const luaL_Reg espnow[] = {{"start", nowStart}, {"stop", nowStop}, {"channel", nowChannel}, {"send", nowSend},
        {"message", nowMessage}, {"burst", nowBurst}, {"status", nowStatus}, {nullptr, nullptr}};
    luaL_newlib(L, espnow);
    lua_setglobal(L, "espnow");
    const luaL_Reg air[] = {{"node", airNode}, {"set", airSet}, {"info", airInfo}, {"press", airPress}, {"step", airStep},
        {"millis", airMillis}, {"stranger", airStranger}, {"refuse", airRefuse}, {"reset", airReset}, {nullptr, nullptr}};
    luaL_newlib(L, air);
    lua_setglobal(L, "air");
    EXTRA(L);
    lua_newtable(L);
    for (int i = 0; i < argc; i++) lua_pushstring(L, argv[i]), lua_rawseti(L, -2, i - 1);
    lua_setglobal(L, "arg");
    lua_pushcfunction(L, traceback);
    if (argc < 2 || luaL_loadfile(L, argv[1]) || lua_pcall(L, 0, 0, 1)) {
        fprintf(stderr, "%s\n", lua_tostring(L, -1));
        return 1;
    }
    lua_close(L);
    return 0;
}
