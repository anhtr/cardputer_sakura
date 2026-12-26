# 0037. Apps leave 16 KB of the heap free

- **Status:** Accepted (adds to ADR 0017 and ADR 0020)
- **Date:** 2026-12-26

## Context

LoRa Lab reset the device twice ("panic" in the event log), about 1.5 and 4
minutes after it was opened, while the owner was changing pages. The device log (boots 50 and 51)
shows the lowest free heap at about 220 bytes while it ran.

An app's memory limit is "free heap minus a reserve", worked out once at its
start (`memory_policy.h`). That was meant to make the app fail, not firmware
code. It doesn't hold, for two reasons:

- **The screen buffer comes later.** `screen.buffered(true)` takes 32 KB after
  the limit is set, more than the 24 KB reserve of an app without network.
- **The limit counts what Lua asks for.** The heap adds about 16 bytes to each
  block (`apps/memtest`: 1000 small tables, 40 KB for Lua, 56 KB of heap).

Lua lets garbage grow to twice the live data before it finishes a collection.
LoRa Lab's 84 KB of live data can never reach that, so its garbage filled the
heap instead. RadioLib then allocates a few bytes for each transfer with `new`,
which aborts when it fails. Screen Lab, IMU Lab and others had come as low
(80 to 440 bytes) but were lucky in what ran next.

## Decision

- **Lua's allocator also refuses to grow when less than 16 KB of heap would
  stay free** (`kKeepFree`). Lua answers a refusal by collecting all garbage
  and asking again. Only if that isn't enough does the app stop with "not
  enough memory", on the error screen.
- **Everything Lua does for an app runs protected**, building key events and
  setting up the libraries included. A Lua allocation that fails outside
  `pcall` resets the device, and refusals are now more likely.
- The free heap is measured once per KB of growth, not at every allocation.
- The number and the logic are in `memory_policy.h` (tested on the host). The
  protected `lua_host.cpp` only calls it, with the owner's yes.
- The limits and reserves stay as they are.

## Consequences

- Firmware code has at least about 15 KB to work with whatever an app does.
  Free memory can still be in pieces: 16 KB free is not one 16 KB block.
- An app that really needs the last 16 KB now gets an error screen where it
  might have got away with it.
- A full collection takes longer than a step of the usual incremental one, so
  an app that makes much garbage may skip a frame now and then.
- Checked in a 32-bit simulation with the heap's cost per block: without the
  check LoRa Lab ran out in every run, with it in none. On the device, the
  heap columns of the device log show whether it holds (`heap_min_minute`
  should stay near 16 KB or above while an app runs).

## Alternatives considered

- **A larger reserve:** simulated up to 88 KB instead of 24, and LoRa Lab
  still ran out. Lua only stops at the limit, and garbage grows until then.
- **Collecting more often in LoRa Lab only:** other apps would keep the
  problem, and every new app would have to know.
- **Telling Lua to collect earlier for all apps** (a shorter pause): in the
  simulation the lowest free heap was still under 200 bytes.
- **RadioLib without `new`** (`RADIOLIB_STATIC_ONLY`): stops this one crash,
  not the next firmware code that finds the heap empty.
