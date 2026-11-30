# 0012. The launcher updates itself on request, without Sakura

- **Status:** Accepted (not yet tried on the device)
- **Date:** 2026-11-29

## Context

Launcher changes used to need a USB flash. The owner wants launcher updates
from releases, but a broken launcher is the one failure that can still need
USB, so it should not install on its own. The owner may retire Sakura one day,
so the launcher must not depend on it.

## Decision

- "Update Launcher" in the launcher's Config menu (`sakura_selfupdate.cpp`)
  connects to Wi-Fi with the launcher's own saved networks, reads the newest
  release's `version.txt` (`launcher=`, `launcher_name=`, `launcher_size=`,
  `launcher_sha256=`), and asks before installing a newer build. It never
  updates by itself.
- It creates a temporary slot in free flash, downloads `launcher.bin` into
  it, checks the SHA-256 and the image, and restarts into it. The old
  launcher stays untouched.
- The new launcher starts normally with its menu up (no auto-boot) and, if
  it is still running after 15 s, copies itself into the launcher slot,
  removes the temporary slot and restarts. The boot selection then goes back
  to the app chosen before.
- Before that copy, a power-off and on returns to the old launcher, which
  removes the temporary slot and reports the failure.
- Its state lives in its own NVS namespace, `sakura_l`. Every save that a
  later step depends on is checked, and the temporary slot's address is
  saved before the slot is created and kept until it is really removed.
- Upstream's own self-copy at startup is switched off by a patch; ours calls
  it only for a launcher started from another slot some other way.

## Consequences

- Launcher updates no longer need USB, and work with or without Sakura.
- Each update rewrites the partition table twice (add and remove the
  temporary slot), with the same accepted risk as ADR-0011.
- A new launcher that passes its 15 s but is broken later has already
  replaced the old one and needs USB.
- The download relies on the launcher's built-in root certificates
  reaching GitHub's release servers.

## Alternatives considered

- **Automatic launcher updates like Sakura's.** A bad launcher is the costly
  failure, so it gets an explicit yes.
- **Sakura downloads and hands over the launcher update.** Ties the launcher
  to Sakura, which the owner may retire.
- **Upstream's self-copy as is.** It copies at once on startup, before the new
  launcher has proven it runs.
