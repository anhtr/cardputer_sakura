# 0004. Every push to `main` that passes CI ships through GitHub Releases

- **Status:** Accepted (recorded after the fact)
- **Date:** 2026-11-28

## Context

The device should stay up to date without a cable, and most changes are made
by coding agents. There is no separate release step anyone would remember to
run.

## Decision

GitHub Actions (`.github/workflows/firmware.yml`) checks and packs the apps,
runs the host tests, builds the firmware and the launcher, and publishes a
GitHub Release for every push to `main` where a build code went up
(ADR-0005). The device checks the newest release every 6 hours or on
"Check for updates" (`u`): it syncs `apps.pak` to the SD card and installs
new firmware. The repo is public so the device can download releases without
a login.

- Finished work goes to `main`; risky or half-done work goes through a pull
  request, which runs every check but is not released.
- `[no release]` in a commit message builds without publishing.
- Releases are built one at a time, and publishing refuses if another
  release appeared during the build.

## Consequences

- Merging is shipping. CI is the only gate before the device, so the host
  tests and the app simulator matter.
- A bad build reaches the device within hours. The rollback described in
  ADR-0009 is what makes that acceptable.
- The launcher updates only when asked (ADR-0012), so a launcher change
  ships to the release but not to the device by itself.

## Alternatives considered

- **Manual releases or tags.** Easy to forget, and agents would need release
  credentials and steps.
- **A separate update server.** More to run and secure; GitHub Releases are
  free and already authenticated for pushes.
