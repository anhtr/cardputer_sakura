# 0041. GPS orbit data: the clock, memory and retries

- **Status:** Accepted
- **Date:** 2026-12-27

## Context

The first download of orbit data (ADR 0040) worked on the device: 4 s, and the
receiver confirmed all 32 satellites. After the Cardputer was restarted, GPS Lab
said "No new data" and the receiver got nothing.

The orbits need the time. The option trusted the clock only once it was set over
Wi-Fi since the last start, and waited 4 s for that. In the event logs the first
time came more than 4 s after Wi-Fi in 19 of 48 starts, and in 18 of them more than
12 s after: the first request was probably lost, and SNTP asks again after about
15 s. When it is asked anew right after a reconnect, the time came within 7 s in 83 of
117 cases, and took more than 12 s in 14.

After any failure the option also stayed quiet for 10 minutes, which hid what went
wrong.

## Decision

- **The time kept over a restart is good enough.** The chip's clock runs on over a
  restart and stops only without power. Nothing else sets it: the launcher does not.
  `clock_sync::known()` says so, and the option uses it for the download and for what
  it gives the receiver.
- **After a power-off it waits up to 20 s,** and asks again every 7 s. Fn+Esc skips it.
- **Its memory comes first,** before Wi-Fi is switched on, because with Wi-Fi on the
  longest free piece was at times just over the 32 KB it needs. If that fails with
  Wi-Fi on, it switches Wi-Fi off and tries once more.
- **A failed connection is tried once more** right away.
- **Only a missing Wi-Fi holds it off for 10 minutes,** so opening the app outdoors
  is not slow every time. After any other failure the next start tries again.
- **A failure says more:** the screen says whether the last data is still good, and the
  event log has the free memory and its longest piece.

## Consequences

- The first start of GPS Lab after a power-off can take up to 20 s longer when the
  time server does not answer.
- The clock drifts until the next sync, by about a second a day at most (estimated). The receiver is told
  to trust it to one second.
- With a server that keeps failing, every start of the app waits for it again.
- Not known yet: how often the home screen lacks the memory. The event log will tell.

## Alternatives considered

- **Only a longer wait:** simpler, but every restart would still wait for a time the
  chip already has.
- **The time from the web server's answer:** the file's name needs the date first, and
  a secure connection is more to fail than a time request.
