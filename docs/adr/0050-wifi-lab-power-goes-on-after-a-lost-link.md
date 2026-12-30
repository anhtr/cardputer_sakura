# 0050. Wi-Fi Lab: the POWER run goes on after a lost link

- **Status:** Accepted
- **Date:** 2026-12-30
- **Amends:** ADR 0049 (what a lost link does)

## Context

The owner ran POWER farther from the router and it ended early. That run's log is not synced yet, but the app does the same with a stand-in
radio whose link breaks for 5 s every 40 s: it is over after 9 minutes, with tries of only one of the five tests, and says "all tests done".

ADR 0049 started a try over when the link was lost, and dropped a test for the rest of the run after the second time. A try takes about
56 s without a break, so a link that breaks once a minute could never finish one. A link gone for 60 s ended the run, and the reason was
gone from the screen after 4 s.

## Decision

- **Only the reading that was cut off is repeated**: one costly half and the cheap ones around it, about 10 s. What was read before stays.
- **A try is left out only if it loses the link 6 times without one more reading**, as 2 dBm may do out of the router's reach. The next round tries again.
- **A link that stays away**: the radio restarts every 40 s, and the run ends after 5 minutes.
- **The page says so**: the reason for an early end stays on top, and a test shows how many tries it lost.
- **Log**: a `power_lost` row for each try left out, and a `power_end` row for each run, with `done`, `key`, `link` or `battery` in `test`.

## Consequences

- Far from the router a run takes longer than the page says.
- A try can now hold readings from before and after a break. Each is compared only with its own neighbors, so the battery's slow fall still cancels out.
- **Not checked on hardware**: that this is what ended the owner's run. The new rows will show it next time.

## Alternatives considered

- **More second chances for whole tries**: with a link that breaks every minute, none would ever finish.
- **Reading on without a link**: the radio does something else then (it looks for the network), and that costs more.
