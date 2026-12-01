# 0024. Apps may dim the backlight while using the LED

- **Status:** Accepted
- **Date:** 2026-12-01

## Context

ADR 0023 holds the backlight at full while an app uses the LED, because
GPIO38 drives both the backlight PWM and the LED's power switch. To keep the
LED powered it also made `screen.brightness()` do nothing from the first
`led.*` call until the app exits.

The LED app now has a screen brightness slider so the owner can see what a
dimmer backlight does to the LED. With `screen.brightness()` ignored, that is
impossible. No other app uses the LED, so nothing depends on the ignore rule.

## Decision

- The first `led.*` call still raises the backlight to 255, and `cleanup()`
  still puts it back to the level from before the app on exit.
- `screen.brightness()` works again at any time. An app that lowers the
  backlight after using the LED gets a flickering or dark LED; that is its
  choice, and `docs/APP_API.md` says so.

## Consequences

- An app can show, measure or deliberately use the shared-power effect.
- An app that dims its screen for its own reasons can break its own LED. The
  docs warn about it; the default (full backlight) stays safe.
- No firmware version bump: no new function, and only the LED app is affected.
  On firmware 0.12 the LED app's slider has no effect.

## Alternatives considered

- **Keep ignoring it and add a separate "really set the backlight" call**:
  two ways to do one thing, to protect apps that do not exist.
- **Keep ignoring it**: the slider could not work.
