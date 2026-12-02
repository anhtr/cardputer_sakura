# 0029. Home screen as a tile grid, with search and Alt shortcuts

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

The home screen was one list: every app by title, then a Settings entry
(ADR 0016). Only 5 rows fit, so it scrolled already with six apps and would
get slower as apps are added. ADR 0016 gave every app a category and said a
grouped view would come later. The owner wanted something like the
launcher's home screen: rectangles for items, Favorites, search, Settings,
and one rectangle per kind of app, all on one screen.

Mockups at the real 240x135 size were compared over several rounds (all in
`docs/mockups/`, from `home_grid_*` to `home_v6_*`): tiles with icons,
icons with labels, short labels, the launcher's own layout, two fonts, six
color themes and seven ways to show the selection.

## Decision

- **A grid of tiles, 3 columns.** A row is added for every 3 tiles, filled
  left to right, so a 10th tile sits at the bottom left. The whole grid is
  drawn, including around the empty cells of a short last row. The title bar
  (20 px) and footer (18 px) keep today's height; the title bar stays empty
  on the grid, and shows the tile's name once one is opened.
- **Tiles:** Favorites, All apps, Settings on top, then one tile per
  category, in the owner's order: Hardware, Tools, Dev, Games, Media,
  Other. Categories with no apps are shown dimmed, not hidden, so the grid
  never shifts. A "Retry SD"
  tile appears only when there is no card. 12 tiles (4 rows) is the limit
  that still reads well; with 9 today, 13 is not expected, and needs another
  layout if it ever comes.
- **Labels:** the full name in the 16 px built-in font (Font2) at 1x, centered.
- **Look:** black and golden yellow (255,194,0); the selected tile or row is
  an inverted cell, filled yellow with black text, for the most contrast.
  The colors are one table (`kTheme` in `app.cpp`); letting the user choose
  is issue #42.
- **Keys:** `;` `.` `,` `/` move (Fn arrows too). Enter opens a tile's list;
  Esc (Fn + `` ` ``, or `` ` `` alone) goes back, from search too; Del only
  erases a letter of the search. The footer shows only what isn't obvious
  ("type to search", "Tab favorite   Esc back"). Any letter or digit starts a search of app
  names (anywhere in the name, ignoring case). Holding Alt shows each tile's
  letter in its top right corner, in light grey like the Alt key's legend;
  Alt + that letter opens the tile. The letter is the first one of the
  tile's name no earlier tile took.
- **Favorites and recent apps:** Tab adds or removes the selected app from
  Favorites in any app list. The Favorites tile lists the 2 most recently
  opened apps, a line, then the favorites. Both are saved on the card in
  `/files_sakura/configs/favorites.txt` and `recent.txt` (one folder per
  line), outside `/apps` so "Re-download apps" keeps them.
- **File sync uploads them** (amends ADR 0025): `favorites.txt` and
  `recent.txt` join `wifi.json` and `sync.json` on the config allowlist, as
  snapshots when they change. The uploaded copy keeps only lines that are a
  valid app folder name. `recent.txt` changes whenever an app is opened, so
  most syncs after using the device add a small snapshot.
- **The `u`, `w` and `b` shortcuts are removed.** Letters now search.
  Updates and Wi-Fi are in Settings; the battery voltage readout (`b`,
  ADR 0013) is dropped.
- **Wi-Fi icon:** the usual fan (a dot and three arcs), right next to the
  battery, 6 px apart. White when connected, grey when off, white dot with grey arcs
  while connecting.
- The grid moves, the letter choice, search matching and the recent list are
  plain C++ in `firmware/src/app/home_logic.h`, tested on a computer by
  `tests/test_home_logic.py`.

## Consequences

- Every category and system entry is one or two presses away, whatever the
  number of apps. Finding one app by name is a couple of letters.
- Lists inside a tile still scroll, 5 rows at a time.
- The system screens drawn by the protected `ui::screen()` (Wi-Fi setup,
  update prompts, Back to launcher) keep the old navy title bar until
  theming reaches them (issue #42).
- The battery voltage and drain rate are no longer shown on the device; the
  device log still records them.
- Hand-copied apps without `category.txt` are sorted by their
  `-- category:` header line, or under Other.

## Alternatives considered

- **Icons in the tiles** (alone or next to the label): icons shrink to 12 px
  at 4 rows and become hard to tell apart; next to an icon the labels had to
  drop to the 8 px font.
- **Short labels in big type** (the launcher's style): needed odd
  abbreviations ("HW", "OFFIC").
- **Hiding empty categories:** fit 6 tiles today, but the grid would change
  shape whenever an app arrived in a new category.
- **A bigger font in the cells:** FreeSans 9pt filled the cells but the owner
  preferred the built-in font; Font2 scaled 1.25x got uneven strokes.
- **Rounded tiles instead of a line grid:** less room for the labels.
- **Other selection styles** (focus ring, pill, corner brackets, side bar,
  underline, text color only) and **other color themes**: kept for the theme
  setting, issue #42.
- **A Search tile:** typing straight from the grid is faster on a device
  with a full keyboard.
