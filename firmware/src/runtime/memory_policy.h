// How much RAM a Lua app gets. NOT protected: these are tuning numbers, so
// they live apart from the sandbox in lua_host.cpp (which is protected).
// Lowering kReserveHeap too far can let firmware code run out of memory while
// an app runs and reset the device, so measure before changing it (see the
// "Memory report" issue).
#pragma once
#include <stddef.h>

namespace memory_policy {

constexpr size_t kMaxHeap     = 200 * 1024;  // never give Lua more than this
constexpr size_t kReserveHeap = 70 * 1024;   // keep for Wi-Fi/TLS and the system
constexpr size_t kMinHeap     = 40 * 1024;   // refuse to start an app with less

// The memory limit for an app that starts while `freeHeap` bytes are free.
// 0 means there is too little memory to start it.
inline size_t appLimit(size_t freeHeap) {
    if (freeHeap <= kReserveHeap) return 0;
    size_t limit = freeHeap - kReserveHeap;
    if (limit > kMaxHeap) limit = kMaxHeap;
    return limit < kMinHeap ? 0 : limit;
}

}  // namespace memory_policy
