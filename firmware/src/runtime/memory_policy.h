// How much RAM a Lua app gets. NOT protected: these are tuning numbers, so
// they live apart from the sandbox in lua_host.cpp (which is protected).
// Lowering a reserve too far can let firmware code run out of memory while
// an app runs and reset the device, so measure before changing it:
// Settings > Memory report (app/memreport.h, issue #11) runs apps/memtest at
// each network level and logs the lowest free heap during each run.
#pragma once
#include <stddef.h>

namespace memory_policy {

// What an app declared it needs from the network (its "-- network:" line,
// ADR 0017). Decides whether Wi-Fi is on while it runs, and how much memory
// is kept back for the system instead of given to Lua.
enum class Network { None, Wifi, Https };

constexpr size_t kMaxHeap = 200 * 1024;  // never give Lua more than this
constexpr size_t kMinHeap = 40 * 1024;   // refuse to start an app with less

// Kept back for the system while the app runs. Every level keeps a cushion,
// so that when memory runs out it is the app that fails ("not enough
// memory"), not firmware code (SD files, sound, the battery log, the error
// screen); allocator overhead also makes real use 10 to 20% above what Lua
// counts. The free heap is measured after Wi-Fi was turned on or off, so the
// Wi-Fi driver itself is already accounted for.
// These are estimates until the memory report (issue #11) measures them.
constexpr size_t kReserveNone  = 24 * 1024;  // cushion only (Wi-Fi off)
constexpr size_t kReserveWifi  = 32 * 1024;  // + Wi-Fi/TCP buffers under traffic
constexpr size_t kReserveHttps = 70 * 1024;  // + one TLS connection (today's value)

constexpr size_t reserve(Network n) {
    return n == Network::Https ? kReserveHttps : n == Network::Wifi ? kReserveWifi : kReserveNone;
}

// The memory limit for an app that starts while `freeHeap` bytes are free.
// 0 means there is too little memory to start it.
inline size_t appLimit(size_t freeHeap, Network network) {
    size_t keep = reserve(network);
    if (freeHeap <= keep) return 0;
    size_t limit = freeHeap - keep;
    if (limit > kMaxHeap) limit = kMaxHeap;
    return limit < kMinHeap ? 0 : limit;
}

// What an app always leaves free, whatever its limit says (ADR 0037). The limit
// is worked out once, before the app takes its 32 KB screen buffer, and counts
// what Lua asks for, not the ~16 bytes the heap adds to each block. So an app
// could stay under its limit and still use up the heap, and firmware code that
// then asks for a few bytes resets the device.
constexpr size_t kKeepFree  = 16 * 1024;
constexpr size_t kBlockCost = 16;

// Asked before Lua's memory grows. Measuring the heap takes a few
// microseconds, so it is only done once for each KB of growth.
class FreeFloor {
public:
    void reset() { left_ = 0; }
    // May Lua take `grow` more bytes? `measureFree()` returns the free heap.
    template <typename F>
    bool allows(size_t grow, F measureFree) {
        size_t cost = grow + kBlockCost;
        if (cost > left_) {
            size_t free = measureFree();
            left_       = 0;
            if (free < kKeepFree + cost) return false;
            left_ = free - kKeepFree;
            if (left_ > cost + kRecheck) left_ = cost + kRecheck;
        }
        left_ -= cost;
        return true;
    }

private:
    static constexpr size_t kRecheck = 1024;
    size_t left_ = 0;  // what may be taken before the next measurement
};

// Parses the contents of an app's network.txt ("none", "wifi", "https",
// written by tools/pack_apps.py). Anything else, or no file, means None.
inline Network parseNetwork(const char *s) {
    if (!s) return Network::None;
    while (*s == ' ' || *s == '\t') s++;
    auto is = [&](const char *w) {
        size_t i = 0;
        for (; w[i]; i++)
            if (s[i] != w[i]) return false;
        return s[i] == 0 || s[i] == '\n' || s[i] == '\r' || s[i] == ' ' || s[i] == '\t';
    };
    if (is("https")) return Network::Https;
    if (is("wifi")) return Network::Wifi;
    return Network::None;
}

}  // namespace memory_policy
