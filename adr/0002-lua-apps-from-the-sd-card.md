# 0002. Features are Lua apps loaded from the SD card

- **Status:** Accepted (recorded after the fact)
- **Date:** 2026-11-28

## Context

New features should not need a firmware rebuild and reflash, and a buggy
feature must not take the device down. The ESP32-S3 has about 512 KB of SRAM
and this board has no PSRAM; Wi-Fi and TLS take a large share of it. The
firmware also has to stay in control of the device so its own updater and
safety checks keep working.

## Decision

Features are Lua 5.4 apps in `apps/`, one folder each, synced to
`/sd/apps` from releases (`apps.pak`). The firmware embeds the Lua
interpreter (`firmware/lib/lua/`, `LUA_32BITS`) and runs one app at a time:

- apps can only call what `firmware/src/runtime/api.cpp` exposes
  (`docs/APP_API.md`);
- every app gets its own memory budget through a custom allocator
  (`memory_policy.h`), and a debug hook catches apps that stop responding;
- CI compiles apps to bytecode and runs each one in a simulator with random
  key presses (`tools/check_apps.sh`).

## Consequences

- An app-only change ships without rebuilding or reflashing the firmware.
- A crashing app shows an error screen and returns to the home screen.
- Apps cannot run native code or reach hardware the API does not expose.
  New abilities need a C++ function in `api.cpp` and a firmware release.
- Bytecode depends on the Lua build settings (`LUA_32BITS`), so those are
  protected.

## Alternatives considered

- **MicroPython (or another interpreter) inside the firmware.** It is built to
  be the whole firmware, wants one fixed heap up front, and would need a
  second set of bindings. Possible through its embed mode, but a poor fit for
  a small guest runtime next to a C++ updater.
- **MicroPython as the whole firmware (UIFlow 2).** Gives up the C++ updater
  and safety net. It can still run as a separate guest of the launcher
  (ADR-0007).
- **Native C++ apps loaded from the SD card** (an ELF loader, as Flipper Zero
  does). No sandbox, apps break on firmware updates, and executable RAM is
  scarce without PSRAM.
- **WebAssembly.** Sandboxed, but 64 KB memory pages are heavy for this RAM
  and it would add another runtime and API to maintain.
