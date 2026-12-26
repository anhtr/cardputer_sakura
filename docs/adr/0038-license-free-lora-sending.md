# 0038. The firmware sends LoRa only as the US allows without a license

- **Status:** Accepted (replaces the sending limits of ADR 0036)
- **Date:** 2026-12-26

## Context

ADR 0036 kept every transmission inside 902-928 MHz in the firmware, but left
the power to the app, whose limit break allowed the chip's full 22 dBm at any
bandwidth. The owner is in the US and asked that the device can only send what
is allowed there without a license. The band alone doesn't settle that: what
is allowed in it depends on the bandwidth and the power.

The rules, for one channel without hopping (our reading, not legal advice):

- [47 CFR 15.247](https://www.law.cornell.edu/cfr/text/47/15.247): digital
  modulation at least 500 kHz wide (6 dB) may use 1 W (30 dBm) with an antenna
  of up to 6 dBi, and at most 8 dBm in any 3 kHz. Semtech measured
  [808 kHz or more](https://dtsheet.com/doc/1842140/lora%E2%84%A2-and-fcc-part-15.247--measurement-guidance)
  for LoRa's 500 kHz setting, and -1.4 dBm in 3 kHz at 20 dBm.
- [47 CFR 15.249](https://www.law.cornell.edu/cfr/text/47/15.249): anything
  narrower may make 50 mV/m at 3 m. P = E²d²/30 gives -1.2 dBm radiated, so
  -4.2 dBm at the chip with the cap's
  [3 dBi antenna](https://docs.m5stack.com/en/cap/Cap_LoRa-1262). The SX1262's
  power steps are accurate to 2 dB
  ([datasheet](https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1177/DS_SX1261_2_V2-2.pdf),
  table 3-9).
- [47 CFR 15.215(c)](https://www.law.cornell.edu/cfr/text/47/15.215): the
  signal's 20 dB bandwidth has to stay in the band. That is wider than the
  LoRa setting (Semtech: 148 kHz at 125, 308 kHz at 250).

## Decision

`lora_logic::txProblem()` decides, and `lora_lab::send()` refuses the rest, so
no app and no setting can get around it:

- **Where:** the center is at least two bandwidths inside 902-928 MHz. At
  500 kHz that is 903 to 927 MHz; 903.0 is LoRaWAN's lowest 500 kHz channel
  and the one
  [Semtech's band edge test](https://www.mouser.lt/pdfDocs/AN120062_BestPracticesforFCC_Rev_1_0_FINAL.pdf)
  uses.
- **How loud:** at most -7 dBm below 500 kHz (2 dB for the chip and nearly
  1 dB more), anything the chip can do (22 dBm) at 500 kHz.
- **The default power is -7 dBm** instead of -5.
- **LoRa Lab's limit break only widens listening** (down to 863 MHz).

The other limits of ADR 0036 stay: armed only, 5 s at most, a timeout in the
radio, no continuous carrier.

## Consequences

- 125 and 250 kHz, Meshtastic's and LoRaWAN's settings included, only reach a
  short way. 500 kHz is the setting for distance.
- Meshtastic's lowest US channel (902.125 MHz at 250 kHz) can be heard but not
  answered.
- **What software can't settle:** the figures count on the antenna that comes
  with the cap; one with more gain radiates more. Harmonics and other stray
  signals depend on the cap's hardware and were not measured. M5Stack's page
  for the cap names no FCC certification, and we couldn't confirm one.
  Equipment for sale normally needs it;
  [47 CFR 15.23](https://www.law.cornell.edu/cfr/text/47/15.23) exempts
  home-built devices for personal use, which may or may not cover this.
- Another country needs its own numbers here.

## Alternatives considered

- **Keep the power limit in the app:** the limit break, or any other app,
  could send against the rules.
- **Frequency hopping**, which allows up to 1 W at 125 kHz: 50 or more
  channels, a schedule, and a receiver that follows it. Too much for a test
  bench.
- **Send only at 500 kHz:** simplest and clearly allowed, but the app could no
  longer try the settings most LoRa devices use.
