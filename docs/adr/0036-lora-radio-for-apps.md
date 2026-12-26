# 0036. LoRa radio for apps

- **Status:** Accepted; sending limits replaced by ADR 0038
- **Date:** 2026-12-25

## Context

The owner got the LoRa module for the Cardputer ADV and asked for a hardware
app to try it: raw readings and fine tuning, like the other Labs (ADR 0032 to
0035). Nothing in the firmware knew about LoRa.

**Which module.** The owner didn't name it. M5Stack sells one LoRa cap for the
Cardputer ADV now, the **Cap LoRa-1262** (U214), and sold the Cap LoRa868
(U201) before it. Both carry a Semtech **SX1262** on the same pins, so the
code takes either and says which it found.

**Wiring** ([Cap LoRa-1262](https://docs.m5stack.com/en/cap/Cap_LoRa-1262),
[Cardputer-Adv](https://docs.m5stack.com/en/core/Cardputer-Adv),
[Cap LoRa868](https://docs.m5stack.com/en/cap/Cap_LoRa868)):

| Signal | Pin | Also used by |
|---|---|---|
| SCK, MISO, MOSI | G40, G39, G14 | **the microSD card** (its own select is G12) |
| NSS, RST, DIO1, BUSY | G5, G3, G4, G6 | nothing |
| Antenna switch | P0 of a PI4IOE5V6408 at 0x43 on G8/G9 | keyboard, codec and motion sensor share the bus |
| GPS (not used here) | G13, G15 | nothing |

- On the Cap LoRa-1262, P0 high turns the antenna switch on; the Cap LoRa868 has no
  expander and no switch to control.
- [M5Stack's example](https://docs.m5stack.com/en/arduino/projects/cap/cap_lora868)
  sets the radio up with RadioLib: a 3.0 V TCXO, the LDO regulator, a 140 mA
  current limit. Meshtastic's
  [board file](https://github.com/meshtastic/firmware/blob/master/variants/esp32s3/m5stack_cardputer_adv/variant.h)
  has the same pins, and DIO2 as the transmit/receive switch.
- The radio covers 150 to 960 MHz
  ([SX1261/2 datasheet](https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1177/DS_SX1261_2_V2-2.pdf),
  table 3-7), the cap 868 to 923 MHz.
- M5Stack warns not to power the cap without its antenna: it "may be
  permanently damaged".

**Rules for transmitting.** The device's time zone is America/Chicago, so the
US rules are assumed (inferred, not confirmed by the owner). In 902-928 MHz:

- [47 CFR 15.247](https://www.law.cornell.edu/cfr/text/47/15.247) allows up to
  1 W, but only for signals at least 500 kHz wide (6 dB) or that hop over 25
  or more channels.
- [47 CFR 15.249](https://www.law.cornell.edu/cfr/text/47/15.249) allows
  anything else at 50 mV/m at 3 m. That is about -1.2 dBm radiated
  (P = E²d²/30), so about -4 dBm at the chip with the cap's 3 dBi antenna.

A 125 or 250 kHz LoRa signal on one channel is the second kind. This is our
reading of the rules, not legal advice.

## Decision

- **New app functions** (`docs/APP_API.md`): `lora.start/stop/set/receive/
  standby/rssi/sweep/packet/airtime/arm/send/status/info/registers`. They live
  in `firmware/src/app/lora_lab.*` (unprotected), called from `api.cpp`. What
  a setting may be, time on air, and where sending is allowed are in
  `lora_logic.h`, host-tested.
- **RadioLib drives the chip**, pinned to 7.8.1. It is what M5Stack's example
  uses and has the datasheet's workarounds (chapter 15). 8.0.0 (November 2026)
  changed its API; 7.8.1 is the last of the line the examples were written for.
  RadioLib can block when a radio fails: `lora_lab` looks for the chip itself
  first (RadioLib takes up to 10 s), starts sending itself, and its pin layer
  ends any wait for BUSY after 0.3 s.
- **Off until asked.** `lora.start()` resets the radio, checks that an SX1262
  answers (about 60 ms when no cap is there), turns the antenna switch on, and sets
  safe defaults: 915.0 MHz, 125 kHz, SF9, -5 dBm, not sending.
- **The SD card's bus is shared by turns.** RadioLib and the SD library both
  use Arduino's `SPI` object, whose lock each holds for a whole transfer, so
  the battery task's log writes and the radio never overlap.
- **Sending is held back in the firmware**, unlike the other Labs' limits,
  because it can harm the hardware and other people's radio use:
  - only after `lora.arm(true)`, which every start and exit clears, and which
    needs the antenna switch to read back as on (or the user's word that the
    cap is a Cap LoRa868, which has none);
  - only with the whole signal inside 902-928 MHz;
  - one packet a call, at most 5 s on the air, with a timeout in the radio
    itself, so it stops even if the firmware hangs;
  - no continuous carrier.
- **The app adds the rest.** It asks "Is the antenna on?" before arming, sends
  one packet per key press, and keeps the power at -5 dBm below 500 kHz of
  bandwidth. Its limit break lifts that power limit and lets it *listen* down
  to 863 MHz.
- **Undo on exit.** `api::cleanup()` calls `lora_lab::restore()`: transmission
  ended, radio asleep, antenna switch as it was, chip select held high. The
  low-battery power-off (ADR 0026) does the same.
- **Received by polling.** DIO1 is read once a loop and SPI only when it is
  high, so no interrupt handler and no cost while idle. Four packets are kept.
- **Logging** (ADR 0021, 0028). `lora` with the settings
  (`"915.000 sf9 bw125 4/5 -5dBm"`) once a run of changes settles, `lora`
  `"off"` at the exit, and one `lora_tx` row each time sending starts.

## Consequences

- **Sakura holds the radio's chip select (G5) high from startup.** Until
  something drives G5 it floats, and a selected radio talks over the SD card,
  so the card might not be seen with the cap plugged in. M5Launcher holds G5
  high "for SD card compatibility", but that ends when it restarts into Sakura.
  `main.cpp` (protected; the owner said yes to this line) calls
  `lora_lab::deselect()` just before `storage::mount()`. G5 is then an output
  whether or not a cap is there, so another accessory on the 14-pin header
  must not drive that pin.
- The band scan reads the signal strength at each step with the current
  bandwidth. It shows where something is, not a calibrated spectrum, and the
  radio receives no packets while it runs.
- Meshtastic, MeshCore and LoRaWAN packets show as raw, mostly encrypted bytes. The app
  decodes none of them.
- One module can receive others and scan, but a range test needs a second one.
- The firmware grows by RadioLib's SX126x part (size in the pull request).
- To check on the device: the radio is found; the noise floor is plausible
  (around -110 to -120 dBm at 125 kHz, an estimate); the SD card is seen at
  startup and keeps working; a packet sent with the antenna on ends in SENT,
  not SEND ERR.

## Alternatives considered

- **Our own SX1262 driver**, as `imu_lab` does for its sensor: no dependency,
  but the chip has a dozen undocumented quirks that RadioLib already handles,
  and nobody could test ours before it reached the device.
- **RadioLib 8.0.0**: a month old, with a changed API. Same reasoning as for
  M5GFX 0.3.0.
- **All limits in the app** (as ADR 0032): fine for a screen, not for a
  transmitter. A bug in any Lua app could then send outside the band.
- **Full power at 125 kHz by default**, as most hobby firmware does: it is
  what 15.247 allows only with hopping. The limit break leaves that choice to
  the owner.
- **Setting the chip select in `app_setup()`** instead of `main.cpp`: no
  protected file, but the card would already have failed to mount for the
  secrets and event log code that runs before it.
