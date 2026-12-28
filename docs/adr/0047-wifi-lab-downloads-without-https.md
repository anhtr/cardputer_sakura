# 0047. Wi-Fi Lab downloads its test file over plain HTTP, from Ubuntu's archive

- **Status:** Accepted
- **Date:** 2026-12-28
- **Amends:** ADR 0034 and 0046 (which file SPEED, LOAD and SWEEP download)

## Context

SPEED, LOAD and SWEEP downloaded a `firmware.bin` from this repo's releases. On the device that has never worked. With the address
changed to one that needs a single redirect, SWEEP still got no download at any power, while no ping was lost down to 2 dBm
(the owner's photo, 2026-12-28).

The device's own logs point to memory:

- One HTTPS request takes about 63 KB while it runs: the memory test of 2026-12-02 (`apps/memtest`, boot 27) started one with
  71,600 bytes free, and the lowest point of that run was 8,020.
- Wi-Fi Lab has 52 to 62 KB free while it is open (boot 70).
- During three failed sweeps the lowest point was 36,860 bytes. So the secure connection never got as far as taking its memory.

That the memory is the cause is inferred from these numbers. The firmware gives only "request failed" as the reason.

## Decision

- **Plain HTTP for the test file.** It needs no TLS memory, and the bytes are thrown away, so there is nothing to protect.
- **From `archive.ubuntu.com`**: `ubuntu/dists/noble/main/binary-amd64/Packages.gz`, 1.8 MB, unchanged since the release of Ubuntu 24.04 in
  April 2024. Ubuntu's package archive is served over plain HTTP on purpose. GitHub answers plain HTTP only by sending you on to HTTPS.
- **The app keeps `-- network: https`**, though it no longer uses it: that level holds back the most memory for the system.
- **SWEEP keeps the reason on the screen** when the pings had to decide alone.

## Consequences

- KB/s is the speed from Ubuntu's server, and the wait before it has no TLS and no redirect. Neither says how long a firmware update takes.
- LOAD measures the radio with less work for the chip than an HTTPS download would be.
- Ubuntu's server sees the home's internet address and the firmware's version, as any website does. The app downloads only when
  a test runs or LOAD is on.
- If the file moves, the downloads show the HTTP status, and SWEEP goes by the pings.
- **Not checked on hardware** yet.

## Alternatives considered

- **Freeing 20 to 30 KB in the app**, so that HTTPS fits: a bigger change, and a secure connection would still leave the system
  little (8 KB in the memory test).
- **A file on the owner's network**: no internet needed, but something has to serve it.
- **Pings only**: SWEEP works that way now, but a ping is small, and SPEED and LOAD would go.
