# 0016. App categories and a Settings submenu

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

The home screen shows 5 rows. It listed every app by title, then six system
items (Check for updates, Re-download apps, Wi-Fi settings, Battery log,
About, Back to launcher), so even with four apps the list needed scrolling,
and finding an app will get harder as more are added. The owner wants apps
grouped by category, starting with classifying them; the grouped view comes
later. The system items are not apps and should be grouped regardless.

Apps reach the device as bytecode, so the firmware cannot read comments from
`main.lua`; the title and version already travel as `title.txt` and
`version.txt` written by `tools/pack_apps.py`.

## Decision

- Every app declares a category on the third line of `main.lua`:
  `-- category: games`. It is required.
- The names come from a fixed list in `tools/app_categories.txt` (not
  protected): `games`, `tools`, `media`, `hardware`, `dev`, `other`. It
  borrows names from the Bruce App Store's categories but merges the
  radio and hardware ones (Wi-Fi, Bluetooth, IR, RF, RFID, GPIO, USB) into
  `hardware`, because Sakura is not a pentesting firmware and few apps will
  need that split.
- `pack_apps.py` checks the name and writes it to `category.txt` next to
  `title.txt`. CI fails on a missing or unknown category.
- The home screen lists the apps, then one "Settings" entry. Settings opens a
  submenu with the six system items; Del, Esc or `` ` `` returns. The `u`
  and `w` shortcuts still work on the main list.

## Consequences

- A typo cannot create a stray category; adding a real one is a one-line
  change in an unprotected file plus a line in `docs/APP_API.md`.
- The firmware does not use `category.txt` yet. Hand-copied plain-source apps
  have no `category.txt`; the grouped UI will need to read the header line for
  those, as `readTitle()` does for the title.
- System items are one key press further away, except updates and Wi-Fi,
  which keep their shortcuts.

## Alternatives considered

- **Each app ships its own `category.txt`.** Avoids touching the protected
  packer, but metadata would live in two places and nothing would check it.
- **Free-form category names.** Flexible, but typos split groups.
- **A "Settings" header row in the same list.** Keeps one level, but the
  system items would still take most of the 5 rows.
