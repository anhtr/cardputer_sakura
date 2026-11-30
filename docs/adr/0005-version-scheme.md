# 0005. Versions are `MAJOR.MINOR.yymmddNNN`, one per part

- **Status:** Accepted (recorded after the fact; launcher part added 2026-11-29)
- **Date:** 2026-11-29

## Context

The device must tell reliably whether a release is newer, an app-only change
must not reflash the firmware, and people want readable versions. Plain
build counters gave none of the meaning; full semantic versions by hand get
forgotten.

## Decision

- Each part has its own version: the firmware (`fw`), the app bundle
  (`apps`), the launcher (`launcher`), and every app.
- A version reads `MAJOR.MINOR.yymmddNNN`. MAJOR.MINOR is set by hand
  (`VERSION`, or an app's `-- version: X.Y` line). CI adds the UTC date and
  the Nth build of that day.
- `tools/versions.py` raises a part's build code only when that part's own
  files (or its MAJOR.MINOR) changed, and a release is published only when
  some code went up.
- Devices compare the plain build code (`fw=`, `apps=`, `launcher=` in
  `version.txt`). The full names are for display.
- MAJOR is a milestone and only the owner bumps it. MINOR goes up with a new
  feature. Fixes change no version by hand.

## Consequences

- An app-only change never reboots the device; a launcher-only change never
  reinstalls Sakura.
- Build codes only go up, even if the CI clock is behind the last release.
- At most 999 builds per part per day.
- Old releases from before the scheme are handled once in `versions.py`
  (build 10 counts as `0.1.261128010`).

## Alternatives considered

- **One version for everything.** Every app change would reflash the firmware.
- **Plain increasing numbers.** Unique but say nothing to a person.
- **Semantic versions by hand.** Easy to forget or get wrong, and agents
  would have to decide what counts as a patch.
