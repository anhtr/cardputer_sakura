# 0051. A basic MeshCore chat app

- **Status:** Accepted
- **Date:** 2026-12-30

## Context

The owner asked for an app with the most basic functionality of
[MeshCore](https://github.com/meshcore-dev/MeshCore): text messages over LoRa, passed on by
repeaters. LoRa Lab already hears the local mesh (ADR 0036).

**What MeshCore's own basics are.** Its smallest chat firmware (`examples/simple_secure_chat`)
has the Public channel, adverts, contacts and private messages with receipts. The companion
firmware adds rooms, more channels, positions, telemetry and remote control.

**What it takes** (its `docs/packet_format.md` and `docs/payloads.md`, and the code at commit
0ec9083): SHA-256, HMAC, AES-128, Ed25519 signatures, and a shared secret from X25519 on
the same keys. Apps had none of these.

**What may be sent.** Checked again at the source: 47 CFR
[15.247](https://www.ecfr.gov/current/title-47/section-15.247) asks digital modulation for at least 500 kHz of
bandwidth, or for hopping over 50 channels when each is under 250 kHz. MeshCore sends 62.5 kHz on one channel,
so [15.249](https://www.ecfr.gov/current/title-47/section-15.249) is what is left: 50 mV/m at 3 m, which is
-1.25 dBm EIRP. ADR 0038's -7 dBm for this case stands and is not touched here.

## Decision

- **The app** (`apps/meshcore`, category `tools`): the Public channel, the list of who was heard (adverts
  with a valid signature), private messages with three tries and receipts, and our own advert, only when the user
  asks for it. A public text shows how many copies of it came back from repeaters, which at this
  power is the one sign that it got into the mesh.
- **Left out:** repeating for others (MeshCore's companion doesn't either), rooms, channels besides Public,
  positions, telemetry, remote control, phone apps, and radio settings other than the US ones.
- **The protocol is in Lua** (`apps/meshcore/mesh.lua`), so most fixes need no new firmware. It was
  written from the format, not copied. MeshCore is under the MIT license; the file names it and its author.
- **The firmware only adds what Lua can't do** (`crypto.*`, `docs/APP_API.md`): the hashes and AES from Mbed TLS and
  Ed25519 from libsodium, both already part of the Arduino framework (`firmware/src/app/crypto_core.cpp`).
- **The secret key stays in flash** (`firmware/src/app/app_keys.cpp`, NVS `app_keys`), one key pair for each app that asks.
  Apps can sign with it but not read it, and it is never on the SD card, so it can't be synced. Making one
  needs the LoRa radio on: with Wi-Fi off, Espressif
  [calls the chip's random numbers only pseudo-random](https://docs.espressif.com/projects/esp-idf/en/v5.5/esp32s3/api-reference/system/random.html),
  so 32 bytes of the receiver's noise go in as well, which is how MeshCore makes its keys.
- **What people write is never synced.** `/files_sakura` goes to GitHub (ADR 0025), so messages, names and keys of
  others go to `/private_sakura/apps/<app>/` instead (`private.*`, for any app). The app's log, which is synced, holds only counts and
  signal strength.
- **Sending asks first:** "Is the antenna on?" at each start. Without a yes nothing is sent, no receipts either.
- **It listens before it sends**, up to 4 s, as MeshCore does: while the radio is taking in a packet nothing goes out.

## Consequences

- The owner can read the mesh and write to it, with a reach that is far smaller than what is heard: 29 dB below the
  22 dBm that MeshCore devices usually send with. Whether a repeater hears it depends on the place. In LoRa
  Lab's log of 2026-12-26 the strongest repeater came in at -91 dBm. If it sends 22 dBm, it would hear this device at about
  -120 dBm from the same spot, which is at the edge of what LoRa can pick up.
- **Checked on a computer** against MeshCore's own C++ code, compiled there: signatures, shared secrets and
  whole packets are the same byte for byte, and its chat nodes and repeaters accepted ours and the other way round, over direct and repeated ways
  and with lost packets. `tests/data/meshcore_vectors.lua` keeps packets it made, and CI compares the app with them. All
  75 undamaged MeshCore packets in LoRa Lab's logs could be taken apart, and the signatures of all 7 adverts in them were valid.
- **Not checked on the device:** the radio noise for the key, the time that Ed25519 takes, its stack (checking a signature took
  4 KB on a 64-bit computer, and apps share the main loop's 8 KB), and that anyone hears it.
- Erasing the whole flash over USB loses the identity; others then see a new person.
- Anyone holding the SD card can read the chats.
- A key pair for an app needs the LoRa radio. An app without it would need Wi-Fi on, which `new_identity()` doesn't offer yet.
- MeshCore's format may change. Packets of a later version are ignored.

## Alternatives considered

- **MeshCore's own C++ code in the firmware.** Complete, but it wants the radio, the clock, storage and a loop of
  its own, takes tens of KB for its tables, and every fix would be a firmware update.
- **Cryptography in Lua.** AES and SHA-256 would do. Ed25519 with 32-bit numbers would take seconds a message, and
  Lua has no random numbers fit for a key.
- **The key on the SD card,** as the Wi-Fi passwords are (ADR 0018). It would survive an erased flash, but it could be copied, and
  whoever has it can write in the owner's name.
- **500 kHz of bandwidth,** which may be sent with far more power. No MeshCore device would hear it.
