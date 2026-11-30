# 0017. Wi-Fi connects in the background; apps declare their network needs

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

Boot waited for Wi-Fi before showing the home screen: 1 to 3 s at home, up to
12 s away from the saved network (issue #1). And every app paid for Wi-Fi and
HTTPS in RAM (one 70 KB reserve, plus the Wi-Fi driver), although most apps
never use the network and the board has no PSRAM (issue #10).

The memory limit of an app is fixed when it starts (`lua_host::run`), so Wi-Fi
cannot be turned on lazily on the first `net.get`: by then its memory is
already promised to Lua. Apps reach the device as bytecode, so the firmware
cannot read comments from `main.lua` (same as ADR 0016). There is no clock
chip: Wi-Fi (SNTP) is the only way the device learns the time.

## Decision

- **Boot never waits for Wi-Fi.** `main.cpp` starts connecting to the saved
  network in the background (`wifi_setup::start()`) and goes to the home
  screen. With nothing saved it starts offline (ADR 0018). The background
  update check waits quietly for Wi-Fi (20 s, turning it on if it was off),
  without drawing a "Connecting" screen, and tries again in 30 minutes if it
  does not connect. The title bar shows Wi-Fi state (connected, connecting,
  off).
- **One owner for the radio.** `wifi_setup` has `start()`, `on(timeout)`,
  `off()` and `isOn()`; nothing else calls `WiFi.mode()` or `WiFi.begin()`.
  `off()` uses `WIFI_OFF`, which deinitializes the driver and frees its memory.
- **Apps declare what they need** with an optional header line,
  `-- network: wifi` or `-- network: https`; none means no network. The
  packer writes it to `network.txt` (any other value fails CI). The home
  screen turns Wi-Fi off before an app that needs none, and connects (with a
  "Connecting to Wi-Fi..." screen, up to 12 s, skippable) before one that
  does; the app starts either way.
- **Memory follows the level.** `memory_policy::appLimit(free, network)` keeps
  24 KB (none), 32 KB (wifi) or 70 KB (https, today's value) for the system.
  A cushion stays at every level so that running out of memory fails the app,
  not firmware code. `net.get("https://...")` from an app not declared
  `https` returns `nil, "https not declared"` at once.
- **Setting "Wi-Fi: always on / only when needed"** (Settings submenu, saved
  in NVS, default always on). Every boot connects whatever the setting, so the
  clock gets set. With "only when needed", the home screen (`app/net_policy`)
  turns Wi-Fi off once the clock is set this boot (or 30 s after connecting
  without an answer, or 15 s without connecting) and no update check is
  waiting for it. Update checks turn it on themselves, and the home screen
  turns it off afterwards. Later connections ask SNTP to sync again.
- `app/clock_sync` reports "synced this boot" from the SNTP callback. Issue #16
  (timekeeping) can absorb it.

## Consequences

- The home screen appears about a second after power-on, with or without the
  saved network in range. The boot guard's 20 s window is unchanged.
- Apps without network get roughly the Wi-Fi driver plus 46 KB more memory
  (still capped at `kMaxHeap`, 200 KB). Apps that need the network start up to
  12 s slower when Wi-Fi was off.
- An app that uses `net.*` must now declare it. Only `batlog` did; it declares
  `wifi` so its logs stay comparable with earlier ones.
- The reserves (24/32 KB) are estimates. Issue #11 must measure the lowest
  free heap during a memory-hungry app at each level and adjust
  `memory_policy.h`. Until then a memory-hungry app with no network has a
  smaller cushion than before.
- Risk accepted: this touches the updater and Wi-Fi. A bug there can leave the
  device booting fine but no longer updating, which the rollback guard does
  not catch. The change is tried on the device before merging, and "Check for
  updates" still connects interactively.

## Alternatives considered

- **Turn Wi-Fi on lazily on the first `net.get`.** The memory is already given
  to Lua by then; the TLS handshake would fail partway through.
- **One reserve for every app** (today). Simple, but wastes 100+ KB for most
  apps.
- **Apps ship their own `network.txt`.** No protected packer change, but it
  duplicates the header and CI cannot check it.
- **Let the updater turn Wi-Fi off after its own checks.** Then two places
  would decide when Wi-Fi is off; the home screen already owns that decision
  through the setting.
