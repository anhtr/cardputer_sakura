# 0019. A device passphrase encrypts secrets kept on the SD card

- **Status:** Accepted
- **Date:** 2026-11-30
- **Amends:** ADR 0018 (Wi-Fi passwords are encrypted once a passphrase is set)

## Context

ADR 0018 put the saved Wi-Fi passwords on the SD card in plain text, so they
survive a reflash. Anyone holding the card, and every synced copy of
`/files_sakura` (ADR 0014), could read them. More secrets will follow (API
keys for apps, for example), so the fix should serve the whole firmware,
not just Wi-Fi.

A key kept only in flash would protect the card, but a reflash that erases
flash would lose it, and with it every secret: the very thing ADR 0018 was
meant to prevent.

## Decision

- **One device passphrase for the whole firmware** (Settings > Device
  passphrase), typed by the user, at least 8 characters. It is turned into a
  256-bit key with PBKDF2-HMAC-SHA256 (60,000 rounds, random 16-byte salt).
- **The key is kept in flash** (NVS `secrets`), so the passphrase is asked
  once per device, not at every boot. **The card keeps only the salt and a
  check value** in `/files_sakura/configs/passphrase.json`; the check is a
  fixed text encrypted with the key, so a typed passphrase can be verified.
- **Secrets are encrypted with AES-256-GCM** (mbedtls, random 12-byte nonce)
  and stored as `"v1:" + base64(nonce + ciphertext + tag)`: standard AES-GCM,
  so a computer that knows the passphrase can decrypt them.
- **States:** off (no passphrase, secrets in plain text), locked (set, but
  this device has no key: after a reflash or on another device, type it once
  to unlock), on. "Forgot it: start over" sets the old file aside
  (`passphrase_old.json`) and turns it off; secrets saved with it stay
  unreadable until typed again.
- **Changing or removing the passphrase re-saves every secret.** Each owner
  of secrets is listed in `kOwners` in `src/system/secrets.cpp`: it holds its
  secrets in plain text in memory, the key changes, and it saves them again
  (or in plain text when the passphrase is removed). After an unlock each
  owner reads its secrets again. A new kind of secret is added there.
- **No power cut or failed save may lose a secret.** A change writes the new
  key's file (`passphrase.next.json`) and the new key (flash, `nkey`) before
  any owner saves with it; until every owner has saved and the change is
  committed, decrypting accepts the old or the new key, and a change cut
  short is finished at the next boot (`secrets::resume()`). Removal saves
  everything in plain text first and deletes the key and its file only after
  that worked. A save that would need encryption and cannot encrypt writes
  nothing, rather than plain text. Settings files are replaced through a
  `.tmp` copy, which is moved into place, never truncated, if a cut left
  only it. A file that is there but cannot be read is never overwritten.
- **Wi-Fi:** passwords are written as `"password_enc"`. A plain `"password"`
  typed into `wifi.json` on a computer is encrypted on the next save. A
  network whose password cannot be read yet is listed as "(locked)", skipped
  when connecting, and asks for the passphrase when chosen. Networks added
  while locked are saved in plain text until it is unlocked (the screen says
  so). The one network kept in flash for boots without a card stays in
  plain text: it is in the same flash as the key.
- **Secret entry is the same everywhere:** `ui::promptSecret` shows only the
  last typed character; holding Alt shows the whole text until Alt is
  released; a double click on Alt (within 400 ms) keeps it shown until the
  next double click. Every secret typed on the device goes through it.

## Consequences

- The card, and copies of it, no longer reveal secrets once a passphrase is
  set. After a reflash the secrets are not lost: type the passphrase once.
- **Not protected:** someone with the device itself (flash, and so the key,
  can be read over USB; flash encryption would break the launcher's installs
  and the USB recovery path), and a weak passphrase (anyone with the card can
  try guesses on a computer, so length matters more than the round count).
- Setting or unlocking takes a few seconds (PBKDF2 on the ESP32); the round
  count is stored in the file, so it can be tuned once measured.
- A forgotten passphrase loses the secrets saved with it, nothing else.
- Apps cannot use secrets yet; that needs a new app ability (for example
  `secrets.get(name)`), added later.

## Alternatives considered

- **A key only in flash, no passphrase.** Lost on a reflash, taking every
  secret with it.
- **A short PIN.** Easy to type, but a copy of the card falls to guessing in
  minutes.
- **Ask for the passphrase at every boot.** Stronger against someone with
  the device, but boot must not wait for input (the boot guard, ADR 0017),
  and the update path needs Wi-Fi without anyone at the keyboard.
- **Encrypt the whole wifi.json.** The file could no longer be read or
  edited on a computer; only passwords need hiding.
