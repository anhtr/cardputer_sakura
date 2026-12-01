# 0020. Measuring RAM: a memory report on request, heap columns in the battery log

- **Status:** Accepted
- **Date:** 2026-12-01

## Context

The board has no PSRAM, and the memory an app gets is "free heap minus a
reserve" (`memory_policy.h`). ADR 0017 set three reserves (24, 32, 70 KB, by
network level) as estimates and said issue #11 must measure them. Nobody had
measured what Wi-Fi, one HTTPS request, Lua's per-block overhead or the
battery task's stack really cost on this device, nor how low free memory gets
during normal use (issue #12).

Issues #11 and #12 were written before ADRs 0014 and 0017. Since then the
Wi-Fi on/off helpers they asked for exist (`wifi_setup::on/off/isOn`), logs
must go under `/files_sakura` with names never reused, and the battery log is
one new file per boot.

## Decision

- **Memory report, only on request** (Settings > Memory report,
  `app/memreport.cpp`). Never at boot: it would slow every start and run
  inside a new build's 20 s confirmation window. Steps: baseline with Wi-Fi
  off; Wi-Fi connected; a small HTTPS GET (`version.txt`) and one capped at
  32 KB (`firmware.bin`, the `net.get` default limit); after HTTPS; Wi-Fi off
  again; then `apps/memtest` once at each network level (none, wifi, https),
  run through `lua_host::run` with Wi-Fi set to match.
- Each step records the internal heap (`heap_caps_get_info`), the lowest
  free heap **during** the step (`heap_caps_monitor_local_minimum_free_size_*`),
  a 16-bucket histogram of used and free blocks (`heap_caps_walk`) and, at
  the start and end, each task's smallest free stack.
- **The report uses the same code as apps.** `net.get`'s body moved into
  `api::httpGet`, which the report calls, and Wi-Fi goes through `wifi_setup`.
  No second HTTP client and no direct `WiFi` calls.
- **`apps/memtest`** compares `sys.memory()` (what Lua counts) with
  `sys.heap()` (new: free and largest block of the internal heap) for several
  kinds of object, fills Lua to about 12 KB below its limit and does one GET
  (HTTPS where declared, else plain HTTP), and measures
  `screen.buffered(true)`. It writes its rows to `memtest_<boot>.csv` in its
  data folder; the report copies the rows each run added into its own file.
- **One file per run**, `/files_sakura/logs/memory/memreport_<boot>.csv`
  (ADR 0014), instead of the single appended `/memlog.csv` #11 proposed.
- **Battery log: four heap columns** on every row (issue #12): `heap_free`,
  `heap_min_minute` (the battery task already wakes every 10 ms; it samples
  free heap each time and keeps the minute's lowest), `heap_min_boot` and
  `heap_largest`. The battery log is one file per boot, so the new header
  breaks no existing file.

## Consequences

- One copy of `/files_sakura/logs/memory/` gives measured numbers for
  `memory_policy.h`: the "min_in_step" of `app_none`, `app_wifi` and
  `app_https` is what each reserve had left at its worst.
- About 6 KB more firmware; no RAM kept permanently (about 1 KB for the task
  list while the report runs).
- The heap keeps one "lowest free" value. While the report runs, it means
  "lowest since the step started", so `heap_min_boot` in battery rows written
  during a report shows that instead. `heap_min_minute` is unaffected.
- The report needs a saved network for the Wi-Fi and HTTPS steps; without one
  they are skipped and the app runs at the wifi and https levels without the
  driver loaded, which the file notes (`wifi=0`).
- The HTTPS steps download from this repo's latest release, so they need
  GitHub reachable, like the updater.
- No protected file changed.

## Alternatives considered

- **Run memtest once, Wi-Fi off** (as #11 proposed). Sizes only the 24 KB
  reserve; the wifi and https reserves would stay guesses.
- **Use the heap's local-minimum monitor in the battery task too.** Only one
  caller can use it at a time, so it would clash with the report. Sampling
  every 10 ms costs a few microseconds and needs no coordination.
- **Append every run to one file.** Breaks ADR 0014's rule that names are
  never reused, which keeps `/files_sakura` safe to merge.
- **A separate on/off setting for the heap columns.** Four numbers on a row
  that is already written cost nothing worth a setting.
