# 0025. Sync /files_sakura to a GitHub repo set on the device

- **Status:** Accepted
- **Date:** 2026-12-01

## Context

What the device records (logs, app data, settings) sits on the SD card, and
getting it off means a card reader. The owner wants it in a place Claude can
read and analyze without help. Claude sessions can read GitHub repos; they
have no Google Drive or OneDrive connector, and those services would need an
OAuth sign-in flow and tokens that expire or rotate on the device.

ADR 0014 already made `/files_sakura` safe to copy and merge: no file name is
reused, and files made over and over carry the boot number. `configs/` is the
exception (ADR 0018): it is rewritten in place and holds secrets, plain or
encrypted with the device passphrase (ADR 0019).

The device has no PSRAM and room for one HTTPS connection at a time (ADR
0017). There is no clock until Wi-Fi sets it.

## Decision

### Where it goes

- **A GitHub repo set on the device, never built in.** `configs/sync.json`
  holds the repo (`owner/name`), `branch`, `folder` (a path inside the repo,
  may be empty), `auto` (true or false), `interval_min` (default 60) and the
  token.
- **The repo name is a secret**, like the token (below): `"repo"` when plain,
  `"repo_enc"` once encrypted. It is not written anywhere else: not in logs,
  file names or commit messages. Settings shows it on the screen only.
- **Each device has its own folder**: `<folder>/<device>/`, where `<device>` is
  made from the chip (`cp-` and the last 3 bytes of the Wi-Fi MAC in hex, for
  example `cp-a1b2c3`) and shown in Settings. Two devices can share a repo and
  folder without writing the same paths.
- **The device name never changes.** It is read with
  `esp_efuse_mac_get_default()`, the address burned into the chip's eFuse at
  the factory, not the address Wi-Fi is using (software can change that one).
  A reflash, an erased flash or a new card keeps the name; only a new
  ESP32-S3 chip gets a new one, and its files start in a new folder.
- `<folder>/<device>/` mirrors `/files_sakura`, except `configs/`, which is
  uploaded as snapshots (below).

### The token and the repo name

- **A fine-grained GitHub token**, limited to the one repo, with Contents
  read and write. The token and the repo name are secrets like a Wi-Fi
  password (ADR 0019): one new owner in `kOwners` in
  `src/system/secrets.cpp` holds both.
- **Entered on a computer**, since a token is too long to type on the
  keyboard: put `"token": "..."` and `"repo": "..."` in `sync.json` on the
  card. Like a plain `"password"` in `wifi.json`, they are replaced by
  `"token_enc"` and `"repo_enc"` once a passphrase is set. Unlike Wi-Fi, the
  file is rewritten as soon as the device reads a plain one and has the key,
  so the plain copy stays on the card as briefly as possible. With no
  passphrase they stay plain, as Wi-Fi passwords do.
- Settings can also take them typed (`ui::promptSecret`).

### Configs: snapshots, encrypted secrets only

- **Allowlist.** Only config files listed in the sync code are uploaded, each
  through a function that makes the copy to upload. Today: `wifi.json` and
  `sync.json`. A new config file is not uploaded until it is added there.
- **Encrypted secrets are kept, plain ones are left out.** The copy keeps
  `password_enc`, `token_enc` and `repo_enc` and drops `password`, `token`
  and `repo`.
- **Never uploaded**: `passphrase*.json` (its salt and check value let anyone
  guess the passphrase offline; without them the encrypted values cannot be
  attacked), `*_unreadable*.json` (cannot be parsed, so cannot be cleaned) and
  the sync records (below).
- **A snapshot only when something changed**, in
  `<folder>/<device>/configs/<boot>_<UTC>/` (the sync's date and time, or
  `nodate` before the clock is set). The snapshots exist only in the repo.

### What is uploaded, and growing files

- **A record per target.** `configs/sync_state/<id>/` holds one file per
  local folder, listing each uploaded file with its size, modified time,
  uploaded length and git blob ID. Lines are only appended (a later line for
  a name wins), and the file is rewritten with only the latest lines once it
  is more than twice that long. Only one folder's record is in memory at a
  time. The target is repo + branch + folder; `<id>` is an HMAC of the three
  with a random salt kept in `sync_state/salt.txt`, so the folder name tells
  nothing about the repo, and changing any of them starts a new record:
  nothing is skipped because it went somewhere else.
- **The record is only a shortcut.** The device computes git blob IDs itself
  (SHA-1 of `blob <size>\0` + the bytes), so a lost record costs a comparison
  with the repo, not duplicate uploads.
- **Each sync uploads what changed**: a file not in the record, or whose size
  or modified time differs, is read, and uploaded if its blob ID differs. Small
  files (under 4 KB) are always hashed, since the modified time means nothing
  before the clock is set.
- **Growing files are uploaded whole, again, each time they grow.** Logs are
  append-only (header, then rows added and never changed), so:
  - The current boot's files are read up to the size measured when the sync
    starts, cut back to the last full line. A row being written then waits for
    the next sync.
  - Before replacing a file in the repo, the device checks that the part
    already uploaded is unchanged (its hash matches the record, or the
    repo's copy when there is no record).
  - A file from a past boot that grew after its last upload is uploaded once
    more, then never again.
  - If the part already uploaded changed (not expected for a log), the repo's
    copy is never replaced: the new one goes up as `<name>_conflict_<N>`.
- **App data rewritten in place** (`storage.write`) is uploaded again when it
  changes and replaces the repo's copy. Git history keeps every earlier
  version of every file, so a replace loses nothing.

### Commits

- **One commit per sync**, with the Git Data API: a blob per changed file
  (base64, streamed from the card so a file never has to fit in RAM), one
  tree on top of the branch's tree, one commit, then the branch moved forward
  (never forced). If someone else pushed first, the device rebuilds the tree
  on the new commit (the blobs are already there) and tries again, up to 3
  times.
- A sync stops after about 2 MB or 100 files and carries on next time (2
  minutes later when automatic), so a backlog does not hold the radio for
  long. Nothing is committed until the end, so a sync cut short leaves the
  repo as it was (the blobs already sent are unused), and the record is
  written only once the commit is in.

### When it runs

- **Separate from updates.** "Sync now" in Settings works at any time,
  whatever the battery. Automatic sync (`auto`, off by default) runs every
  `interval_min` minutes (default 60).
- **Automatic sync turns Wi-Fi on by itself** if it is off; with "Wi-Fi: only
  when needed" the home screen turns it off afterwards, as after an update
  check (ADR 0017).
- **Automatic sync needs the battery above 50% or USB power**: the High
  phase (ADR 0013), charging, or the battery switched off. It skips Mid and
  Low.
- **Only from the home screen** (`app_loop`), also with the screen off,
  never while an app runs (it may hold the memory HTTPS needs). It runs in
  the foreground with its own screen, so no app can start mid-sync; any key
  stops it. The first one waits 5 minutes after boot, so the update check
  goes first.
- **Never at the same time as the update check**: both run from the same
  loop, one after the other, so there is only one HTTPS connection at a
  time.

## Consequences

- Claude, or any computer, can read the device's files from the repo; the
  repo history keeps every version.
- The repo grows with every re-upload of a growing file (a full copy each
  time). Fine at log sizes; revisit if a file gets large.
- **Risks accepted by the owner:**
  - The token is plain on the card until a passphrase is set, and briefly
    after it is first put there. A deleted file can sometimes be recovered
    from a raw card image, so a token that was once plain should have an
    expiry date.
  - Encrypted secrets are uploaded. They are safe while `passphrase.json`
    stays off GitHub and the passphrase is strong. A copy of the card holds
    both.
  - Network names (in `wifi.json` and the event log) go to the repo, which
    should be private. The device name (`cp-...`) and the folder are not
    secret.
  - Someone holding the device can read the key from flash (ADR 0019) and so
    the token: it can write to the one data repo, nothing else.
- One new owner in `src/system/secrets.cpp` (protected), so the change goes
  through a pull request. The sync code itself is in `src/app/`.
- A same-size rewrite of a file over 4 KB before the clock is set is missed
  until it changes again.

## Alternatives considered

- **Google Drive or OneDrive.** No connector for Claude to read them; OAuth
  sign-in from a computer; refresh tokens that expire (Google, testing mode:
  7 days) or rotate on each use (Microsoft) and must be saved safely; the
  token reaches the whole drive.
- **This repo.** Every push to `main` ships (ADR 0004), and logs do not
  belong in code history.
- **The device serves files on the local network for a computer to pull.**
  No token on the device, but the computer must be on, and a web server costs
  RAM.
- **Contents API, one file per request.** Simpler, but one commit per file
  and GitHub's limit on how many files can be created per minute bites on the
  first upload of a backlog.
- **Upload only the new bytes of a growing file as parts.** Less data, but
  harder to read, and the parts must be joined back.
- **Leave configs out entirely.** Simpler, but loses the settings history the
  owner wants.
- **Leave encrypted secrets out too.** Safer still, but the owner wants the
  configs complete apart from plain secrets.
