# 0040. GPS orbit data over Wi-Fi

- **Status:** Accepted
- **Date:** 2026-12-27

## Context

Indoors, the GPS receiver on the LoRa cap (ADR 0039) heard one satellite at most
for half an hour. Phones do better there, partly because they get the satellites'
orbits over the network. The receiver otherwise reads them from the satellites
themselves, which takes about half a minute of good signal for each.

- **The receiver takes it.** Its
  [datasheet](https://m5stack.oss-cn-shenzhen.aliyuncs.com/resource/docs/products/unit/Unit-GPS%20v1.1/ATGM336H-6N.pdf)
  (section 1.6) says that every module of the series supports assisted GNSS: orbits,
  a rough position and the time. It finds signals down to -148 dBm in a cold start and
  -156 dBm in a hot one (section 2.6), when it knows all that: about six times weaker.
  The messages are in its
  [protocol specification](https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1173/CASIC_Multi-mode_Satellite_Navigation_Receiver_Protocol_Specification.pdf)
  (V6.3.2, `MSG-GPSEPH` and `AID-INI`).
- **How much it helps** is only known from
  [someone's test](https://github.com/badriram/l76k-at6558-agnss) of an older chip
  of the same maker, outdoors: 41 s for a cold start without, 6 s with orbits, time
  and position. Orbits alone, or time and position alone, did little. No test
  indoors was found.
- **The data is public.** NOAA puts what the GPS satellites broadcast into one file a
  day, rebuilt every hour, on [Amazon's servers](https://registry.opendata.aws/noaa-ncn/):
  no account, free to use. About 65 KB zipped, 260 KB plain. GPS only: every source
  found for Galileo wants an account or could not be checked.

## Decision

- **An option, off by default** (`gps.assist()`, the ORBIT DATA row in GPS Lab). It stays
  on or off across restarts.
- **The home screen downloads, not the app.** The download needs about 46 KB, the TLS
  connection about as much again, and Wi-Fi its own; next to an app there is no room.
  So `gps_assist::beforeApp()` runs before Wi-Fi goes off for the app, with a
  screen that Fn+Esc skips, if the option is on, the app is the one that last used
  the receiver, and the copy is an hour old. Without Wi-Fi it waits 10
  minutes before it tries again, so that opening the app outdoors is not slow every time.
- **Unzipped and read on the way.** Only the newest set of each satellite is kept,
  already packed as the receiver wants it: 2.3 KB. `gps_orbits.h` does this and has
  host tests; the inflate code is in the chip's ROM.
- **The copy is on the SD card in `/sakura_cache`**, not `/files_sakura`: it is a
  download, not data of this device, and must not be synced.
- **Given after every start and restart**, once the satellite limits are in: the time,
  the place, then each satellite's orbit. Not if the receiver has a fix.
  Orbits more than 4 hours from their reference time are left out.
- **The place is rough and stays here.** It is the last real fix, rounded to a tenth
  of a degree (about 10 km), written to the device's flash when the app closes,
  and only while the option is on. It never goes to the SD card, a log, or a server;
  the raw messages and the event log only say that there was one. **Off erases** the
  place and the orbits.
- **Nothing for good in the receiver.** The owner does not want a change in it that
  takes this firmware to undo, so `$PCAS00` (save) stays unused, also for the
  satellite limits (ADR 0039). Orbit data goes stale within hours by itself, and is
  gone with the power or a cold start.

## Consequences

- Opening the app takes a few seconds longer once an hour with Wi-Fi up (an estimate),
  and up to 8 s when no saved network is in reach, unless skipped. A server that
  hardly answers can cost up to about 30 s.
- NOAA's server sees the device's internet address and which file it asks for, like
  any website. Not the place.
- The time is needed too. After a restart the clock is still right; after a power-off it
  comes over Wi-Fi, which took more than 4 s after 19 of 50 starts in the event logs.
  So it waits up to 12 s. (The first version waited 4 s, even after a restart, and
  then sent nothing.)
- Right after midnight UTC the new day's file is not there yet. The day before's is
  used, whose newest sets are then two to three hours old.
- A cold start is no longer a fair test of the receiver by itself while the option is on. GPS
  Lab's log says how many orbits were given.
- A trip of more than a few hundred kilometers makes the place wrong until the next
  fix, which may take longer because of it. Off and on again clears it.
- **On the device** (December 26, indoors): the download took 4 s with Wi-Fi off before, and
  the receiver confirmed all 32 satellites. Not known yet: what it gains, and whether
  the home screen always has the memory. In the device
  log, 121 to 180 KB were free with Wi-Fi on and the longest piece was 39 KB; the
  download needs one of 32 KB, and 60 KB left after it has all of its own. If not, it says
  so and the app opens as before. So the download takes its memory before Wi-Fi
  comes on, and a failure is logged with the free memory and its longest piece.
- The first four bytes of `MSG-GPSEPH` are "reserved" in the specification. They are
  filled with the sum of the rest, which that same test found in the maker's own files.

## Alternatives considered

- **The maker's own service**: made for this, but it takes the position in the request,
  and the servers and their terms could not be checked.
- **A job on GitHub that packs the data** every hour: less for the device to do, but
  one more thing to keep running, in the protected release pipeline.
- **`net.get` in the app**: 64 KB at most, no inflate, and 70 KB less memory for GPS Lab.
- **Plain HTTP** to save memory: anyone on the way could send wrong orbits.
- **Almanac data** (rough orbits, good for weeks): the receiver has no message for it.
- **More satellite systems instead**: helps near a window, but not where signals are too
  weak, and the FCC hasn't approved them (ADR 0039).
