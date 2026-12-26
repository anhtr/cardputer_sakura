# 0039. GPS receiver for apps

- **Status:** Accepted
- **Date:** 2026-12-26

## Context

The owner asked for a GPS Lab for the GPS on the LoRa cap, like the other Labs
(ADR 0032 to 0036): settings to tune, raw and interpreted readings, and a
firmware that stays inside the legal limits, if there are any.

**The receiver.** M5Stack's
[Cap LoRa-1262](https://docs.m5stack.com/en/cap/Cap_LoRa-1262) carries an
ATGM336H-6N module
([datasheet](https://m5stack.oss-cn-shenzhen.aliyuncs.com/resource/docs/products/unit/Unit-GPS%20v1.1/ATGM336H-6N.pdf)),
built on the AT6668 chip, with its own ceramic antenna. It sends NMEA text at
115200 baud and takes commands (`$PCAS..` text and binary messages) from the
maker's
[protocol specification](https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1173/CASIC_Multi-mode_Satellite_Navigation_Receiver_Protocol_Specification.pdf)
(V6.3.2, June 2025, in Chinese).

| Signal | Pin | Also used by |
|---|---|---|
| to the receiver (GPS_RX) | G13 | nothing |
| from the receiver (GPS_TX) | G15 | nothing |

M5Stack's pages for the cap and the
[Cardputer-Adv](https://docs.m5stack.com/en/core/Cardputer-Adv) list nothing else on
these pins, so unlike the LoRa radio it can't disturb the SD card, the keyboard or
the radio, and nothing has to happen at startup. No power switch, reset or
1PPS pin is listed: it runs whenever the cap has power.

**The law, in the US** (our reading, not legal advice):

- **Which satellites may be received is regulated.** The FCC treats a receiver of
  a foreign navigation system as an earth station that needs a license, unless
  that system was approved for the US
  ([47 CFR 25.115(b)(9)](https://www.ecfr.gov/current/title-47/section-25.115)).
  - Galileo's E1 and E5 signals got a waiver in 2018
    ([FCC 18-158](https://docs.fcc.gov/public/attachments/FCC-18-158A1.pdf), read
    from a copy because the FCC's site didn't answer;
    [Commerce Department's summary](https://space.commerce.gov/fcc-allows-u-s-use-of-galileo-navigation-signals/)).
  - In 2025 the FCC wrote that a foreign system needs its approval before someone
    in the US may operate equipment that uses it, and that Galileo "is the only
    non-U.S. GNSS constellation that has sought and received Commission approval"
    ([FCC 25-20](https://docs.fcc.gov/public/attachments/FCC-25-20A1_Rcd.pdf),
    paragraph 21). Paragraph 50 calls the GLONASS and BeiDou signals
    "unauthorized", but only asks for comment on whether receiving them breaks
    the law. That it violates the FCC's rules is how note 107 sums up a letter of
    the FCC's chairwoman (May 14, 2024), not a finding of that document.
  - Its 2026 rewrite of the satellite rules left that requirement alone
    ([91 FR, October 26, 2026](https://www.govinfo.gov/content/pkg/FR-2026-10-26/pdf/2026-21818.pdf),
    paragraph 28).
  - Many phones receive GLONASS and BeiDou in the US all the same. We found no case
    against a person using such a receiver, which doesn't make it allowed.
- **GPS itself, and WAAS**, the FAA's correction signal, are the US's own. That
  WAAS needs nothing more is inferred. Its satellites are PRN 131, 133, 135 and
  138 ([gps.gov, January 2026](https://www.gps.gov/sites/default/files/2026-02/L1CA-PRN-code-assignments-2026-Jan_2.pdf));
  the other SBAS satellites belong to other countries.
- **No limits on power or frequency.** A receiver sends nothing, and one above
  960 MHz is exempt from Part 15's technical rules; it must not cause
  interference and has to accept it
  ([47 CFR 15.101(b)](https://www.law.cornell.edu/cfr/text/47/15.101)).
- **The speed and height limits GPS receivers are known for** come from export
  rules (now 600 m/s, for some receivers:
  [Commerce Department overview](https://www.space.commerce.gov/wp-content/uploads/2022-03-US-export-controls-GPS-GNSS-equipment.pdf)).
  They bind exporters, not someone using one here. The module's datasheet states no
  such limit; whether its maker built one in could not be verified.

The module is sold with all six systems on, so out of the box it receives systems
the FCC hasn't approved.

## Decision

- **New app functions** (`docs/APP_API.md`): `gps.start/stop/status/fix/sats/line/
  set/settings/restart/info`. They live in `firmware/src/app/gps_lab.*`, called from
  `api.cpp`; the commands, the messages and the limits are in `gps_logic.h`,
  host-tested. No library: the protocol is text, and TinyGPSPlus (M5Stack's
  example) has neither the limits nor the binary settings.
- **The firmware uses only GPS, Galileo and WAAS** (`gps_logic::allowed()`):
  - The first two things it sends the receiver are which WAAS satellites and which
    systems to receive, at every start and after every restart. They are made in
    one place and can't name another system. WAAS is limited to its own satellites, and off by default.
  - It does so **at every startup** too, whether or not an app uses the receiver:
    `app_setup()` calls `gps_lab::limitAtStart()`, which works in the background
    from the home screen's loop. It listens first, sends only those two commands,
    checks for 5 s that the other systems are gone, and closes the line. Without a
    receiver nothing is ever sent: G13 is left alone, and it stops listening
    after 13 s. If an app takes the receiver over or leaves before it was told, it
    starts again. The event log gets a `gps_limit` row: `on`, or what went wrong.
  - An app can change settings but not send commands, so none can get around it.
  - It checks: every message says which system it is about. Messages about other
    systems are dropped and counted, a position made with one of their satellites
    is held back, and the receiver is told again every 5 s until they stop. A
    position, raw or not, is only given out once the messages of that same fix
    named its satellites; if they are missing or damaged, it is not.
- **Never saved in the receiver.** Its save, firmware upgrade and factory reset
  commands are not used: turning the power off undoes everything.
- **Undo on exit.** `api::cleanup()` calls `gps_lab::restore()`: 1 fix a second,
  the usual messages, the receiver's own limits as they were read before the first
  change. The other systems are left off.
- **Everything runs from the home screen's or the app's loop**: no task, no interrupt
  handler of ours,
  about 7 KB of memory while an app uses it, none otherwise. The receiver
  is looked for at other speeds in case another firmware changed its speed, and
  moved back to 115200.
- **Positions are private.** App data and logs are synced to a GitHub repo (ADR 0025).
  The event log's `gps` rows hold settings only. GPS Lab's own log leaves out
  position, height and speed unless the user turns LOG POS on, and then says that
  it gets synced. DRIFT, and the log, show how far a position wanders in
  meters from its own middle, which says nothing about where that is.
- **Coordinates are whole numbers** (1e-7 degrees). Lua's 32-bit floats are off by up
  to a meter.

## Consequences

- Fewer satellites than the module could use: about 15 to 20 above the horizon
  instead of 40 (an estimate). GPS and Galileo alone are enough for a fix under open
  sky.
- **What the firmware can't cover:** the receiver gets power before Sakura runs.
  From power-on, through the launcher (and for as long as its menu stays open),
  until about a second after Sakura's home screen appears, it runs as its maker set
  it, with all systems on and nobody listening. The same goes for a receiver that is
  restarted by a loose contact while no app uses it.
- The startup check costs a serial port and about 5 KB of memory, for 6 s with a
  receiver and 13 s without. No waiting: the home screen comes up as before.
- The receiver draws up to 42 mA at 3.3 V (datasheet) whenever the cap is plugged
  in, with or without this app.
- Another country needs its own list here.
- **Not checked on hardware.** All of this was run against a model of the receiver
  written from its documents. To check on the device: it is found at 115200; RAW
  shows `GPS,GAL` after HAS and BLOCKED stays 0; the binary settings (FIX, MIN SIG,
  MIN ELEV, MIN SATS) show a value rather than `?`; the restarts take the times
  they should.

## Alternatives considered

- **All systems, as the module comes**: better coverage, and what most devices do,
  but not what the owner asked for.
- **The limit in the app** (as ADR 0032): any other app could turn the others on.
- **GPS alone**: the strictest, but Galileo is allowed and doubles the satellites.
- **Saving the limit in the receiver** (`$PCAS00`): the only way to cover the time
  before Sakura runs. But it writes to the module's memory for good, other
  firmwares would find it changed, and it can't be tried without the device. The
  owner can still ask for it.
- **Telling it from the launcher**: earlier, but the launcher is the recovery path,
  and a bug there needs USB to fix.
- **Only when an app uses it**: leaves the receiver on all systems for as long as no
  app does.
- **A free command line for the receiver**: the rawest tuning there is, but it could
  switch on the other systems or start a firmware upgrade.
