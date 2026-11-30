# 0006. Protected areas, PRs for risky changes, rules as an evolving standard

- **Status:** Accepted (recorded after the fact)
- **Date:** 2026-11-29

## Context

Coding agents do most of the work. A bug in the updater, the rollback guard,
the launcher additions, the partition table or the release pipeline can leave
the device booting fine but no longer updating, which only USB can fix.
Strict rules alone also led agents to design around them and put code in the
wrong place.

## Decision

- `CLAUDE.md` lists who edits what. Apps, tests and docs are open. The
  update and recovery path, Lua build settings, partition table, launcher
  additions and release pipeline are protected.
- Protected changes need the owner's yes first and always go through a pull
  request. The PR says what was checked (host tests, builds, sizes) and what
  needs the device. The owner decides when to merge.
- When a protected file mixes risky code with plain tuning, move the safe
  part out (as `memory_policy.h` was moved out of `lua_host.cpp`).
- The rules are a standard that evolves: agents push back, ask, and suggest
  edits when a rule or request is not the best practice, instead of quietly
  working around it. Once the owner decides, it is done their way.
- Agents commit as the owner and credit themselves only with a
  `Co-Authored-By:` trailer.

## Consequences

- The recovery path is changed rarely and always reviewed.
- Agents need to ask more often for system work.
- Logic that can run without a device gets host tests (`tests/`), which CI
  runs before building.

## Alternatives considered

- **No protected areas.** Faster, but one careless change can cost a USB
  recovery.
- **Hard rules with no room to question them.** Led to workarounds in the
  wrong files.
