# 0052. ESP-NOW for apps, a lab, and a yellow display at the other end

- **Status:** Accepted
- **Date:** 2026-12-30
- **Amends:** ADR 0017 (the radio can also be on without a network), ADR 0010 (this repo also builds a program for another board)

## Context

The owner asked what ESP-NOW can do. It is Espressif's way to send short messages from one of its chips to another over the Wi-Fi
radio, with no router. It needs a second board: the owner has two Cheap Yellow Displays (sold by Elegoo) and an e-ink board.

What it needs ([ESP-IDF 5.5, ESP-NOW](https://docs.espressif.com/projects/esp-idf/en/v5.5/esp32s3/api-reference/network/esp_now.html)):

- Wi-Fi started, but not joined. Both ends on the same channel. A radio that is joined to a router stays on the router's channel,
  and one that looks for its router goes through all of them.
- At most 1470 bytes a message with ESP-NOW 2, 250 with 1. Both ends here have 2, because they are built with the same ESP-IDF.
- The next message only after the driver has reported the one before.

`wifi_setup` had no way to turn the radio on without joining a network, and nothing else may turn it on (ADR 0017).

## Decision

- **`wifi_setup::startAlone()`** turns the radio on without a network. It leaves the network first, and `tick()` leaves the radio alone
  until `off()`. The owner agreed to this change in a protected file.
- **`espnow.*` for apps** (`docs/APP_API.md`), in `firmware/src/app/espnow_lab.*`: start, send, take what came in, and a burst for
  measuring that runs in a task of its own, since apps only run 30 times a second. Leaving the app turns the radio off, and the home screen
  starts it again.
- **The app needs no `-- network:` line.** It would only make the home screen join a network that the app then leaves. So the reserve
  for Lua is the one without Wi-Fi, and the radio takes its memory (42 KB in the memory report of 2026-12-01, joined) after
  that. ADR 0037's check on the real free heap keeps the app from using up the rest.
- **What is allowed:** channels 1 to 11, and the power that `wifi.tx_power` gives (at most 20 dBm, ADR 0046). No long range
  mode (Espressif's own kind of signal, 250 and 500 kbit/s): it is none of the kinds that a Wi-Fi device is usually certified for (47 CFR
  2.1043, as in ADR 0046), and whether this module is was not found out.
- **No encryption.** ESP-NOW has it, but both ends need the same key. The app and the API say that anyone near can read the messages.
- **`companions/yellow_display`** is the other end: a PlatformIO project with the same platform version as the firmware. What it
  answers is in `src/node.h`, which uses no hardware, so the host tests run the real app against it. It finds the Cardputer by going through
  the channels, and each hello says which channel it was sent on, because a loud neighbor channel can be heard too.
- **A wrong screen is fixed with a button.** Yellow displays of the same shape have an ILI9341 or an ST7789, some with
  inverted colors. The program asks the chip, and holding BOOT for 2 s goes on to the next kind. Elegoo's has the usual pins but
  for the red LED and the loudspeaker's switch ([its pins](https://www.lcdwiki.com/2.8inch_ESP32-32E_Display)), so red and sound are not used.
- **GitHub builds it** with every push and puts `yellow-display-full.bin` into each release (the owner agreed to that change in the
  workflow, which is protected too). It has no version and never makes a release by itself. Nothing updates the display but the owner,
  over USB.
- **The log has numbers only**: no addresses and no texts, because it is synced.

## Consequences

- While the app runs there is no network, and it takes 1 to 3 s to be back afterwards.
- Every build takes longer, because it builds a third program.
- A change to the messages needs both ends: the app updates itself and the display doesn't. The version in each message makes an old
  display silent, not wrong. `node.h` is the place where the messages are written down.
- **Not checked on hardware**: everything about the radio (the driver's memory, the real speeds and range), the display's picture,
  and its chip's answer. The tests cover how the two ends work together, on a made-up air.

## Alternatives considered

- **Stay joined to the router** and use its channel: no protected change, but the lab would end where the router's reach ends, and the
  radio would leave the channel to look for the router.
- **A network level of its own** (`-- network: espnow`) with a reserve: cleaner for memory, but it changes the packer, the home
  screen and the simulator for one app. Worth it when a second app needs it.
- **A repo of its own for the display's program**: then the messages and the tests would be in two places.
- **ESPHome or an Arduino example at the other end**: nothing there answers these tests.
- **Touch on the display**: each one has to be calibrated first. The BOOT button is on all of them.
