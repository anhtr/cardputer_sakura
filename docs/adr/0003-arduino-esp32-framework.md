# 0003. Arduino-ESP32 (pioarduino) with pinned M5Stack libraries

- **Status:** Accepted (recorded after the fact)
- **Date:** 2026-11-28

## Context

The Cardputer can be programmed with Arduino-ESP32, ESP-IDF, MicroPython /
UIFlow 2, CircuitPython, Rust, or Zephyr. The project wants to lean on
community code for this board, and its own system code needs ESP-IDF
features (OTA, partitions, NVS).

## Decision

Build both the firmware and the launcher with Arduino-ESP32 3.x through the
pioarduino PlatformIO platform, using M5Stack's `M5Unified`, `M5GFX` and
`M5Cardputer` libraries. Pin every platform and library version, preferring
`https://github.com/...git#tag` URLs. Keep M5GFX/M5Unified on the 0.2.x line
(0.2.36 / 0.2.29): 0.3.0 did not detect the Cardputer ADV display and caused a
boot loop.

## Consequences

- Most Cardputer projects and drivers are Arduino code and can be reused.
- Arduino sits on top of ESP-IDF, so `src/system/` can still call IDF APIs
  (`esp_ota_*`, `esp_partition_*`, NVS) directly.
- M5Launcher uses the same stack, which made ADR-0007 a natural fit.
- Library upgrades need a test on the device first (the 0.3.0 boot loop).

## Alternatives considered

- **Plain ESP-IDF.** More control and more boilerplate, with far fewer
  Cardputer-specific examples.
- **MicroPython / UIFlow 2, CircuitPython.** Python on the device, but a
  smaller community for this board and no room for the C++ updater design.
- **Rust (esp-idf-hal / esp-hal), Zephyr.** Work on the chip, but few
  Cardputer projects; Zephyr also expects a different bootloader.
