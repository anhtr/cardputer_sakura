# 0046. Wi-Fi Lab: no screen buffer, only real power steps, the Labs' controls, and tests

- **Status:** Accepted
- **Date:** 2026-12-28
- **Amends:** ADR 0034 (how the app that uses the Wi-Fi radio functions works, and where its limits are)

## Context

The owner's video (firmware 0.25) shows Wi-Fi Lab's screen flashing once a second. The app asked for a screen buffer
(`screen.buffered(true)`) and ignored the answer. When there is no buffer, `screen.*` draws straight on the panel, so each redraw
cleared the whole screen and drew it again in sight.

The buffer needs 32,400 bytes in one piece. With Wi-Fi on there is often no such piece. The device's memory reports (issue #11)
tried it four times at the HTTPS level: with a largest piece of 31,732 bytes it failed, three times, and with 39,924 it
worked, once. About 146 KB were free in all each time. When it does work, it takes its 32 KB from the 70 KB kept back for
a download's TLS connection (issue #9): on 2026-12-04 the app ran with 7 to 22 KB free. That the buffer failed in the video too is
inferred from its half-drawn letters; that run's log is not synced yet.

Two more things came up:

- Espressif's documentation of `esp_wifi_set_max_tx_power` (ESP-IDF 5.5, for the ESP32-S3) lists the powers the radio has: 2, 5,
  7, 8.5, 11, 13, 14, 15, 16.5, 18 and 20 dBm. What lies between is rounded down. So the app's 18.5 and 19.5 dBm were
  18, its 17 was 16.5, and 21 dBm, the one behind the limit break, was 20.
- The owner asked for the other Labs' controls, for a help like LED Lab's and Mic Lab's, and for five more pages. Two of them answer what issue
  #52 left open: the lowest transmit power that still works, and what each setting costs the battery.

## Decision

- **No screen buffer in this app.** Pages say what they consist of (`text()`, `box()`), and `apps/wifilab/paint.lua` compares that with
  what is on the screen and sends only the difference, down to single letters. A new page goes on in
  strips of 10 lines, so the screen is never all dark. `tests/test_wifilab_app.py` runs the real app on a
  stand-in screen, counts the pixels that go dark and come back, and checks that nothing is left over.
- **Only the radio's real power steps**, up to 20 dBm, with or without the limit break. That is 0.1 W; the US allows 1 W for this kind
  of transmitter in this band ([47 CFR 15.247(b)(3)](https://www.ecfr.gov/current/title-47/chapter-I/subchapter-A/part-15/subpart-C/subject-group-ECFR2f2e5828339709e/section-15.247)), but a device may not go over the power it was
  certified with ([47 CFR 2.1043](https://www.ecfr.gov/current/title-47/chapter-I/subchapter-A/part-2/subpart-J/subject-group-ECFR55475dd0ca1a058/section-2.1043)), and the EU's limit is 0.1 W (ADR 0034).
- **LIMIT "on" protects**, as in the other Labs: the listen interval stops at 10 beacons. Off, it goes to 100. That is all it does now.
  It starts on. The log's `limit` column keeps its meaning: 1 when the limit is lifted.
- **The Labs' controls**: Tab for the next page, HELP as the last page, `?` for the help of the page on screen, a tap for one step and holding
  to go on (transmit power, listen interval), `k` for the key beeps. Space, which does a page's one action elsewhere, pings.
- **The app joins the network again once**, 0.7 s after the last change, not at every step.
- **SWEEP** goes down through the power steps, with 20 pings and a 64 KB download at each, and ends at the first step where the download
  fails or half of the pings are lost. "Works" means at most one lost ping and a whole download, at this step and at all above it.
- **POWER** is the battery test of LED Lab and Screen Lab: two ways of running the radio by turns, 17 halves of 2.5 s, each costly half held
  against the cheap ones before and after it. For the transmit power the radio sends pings in both, because the power counts only
  while it sends. Turning the radio off and on has 9 halves, and each starts to count once the network is joined.
- **Tests borrow the settings and put them back**, also when they are stopped, when the page is left, or when the link is lost. The load and the
  log row of every minute wait for them. A step of SWEEP and a result of POWER are log rows; POWER's use three new columns at
  the end (`test`, `drop_mv`, `drop_err_mv`).
- **NETWORKS, WALK and RAW** show other people's network names, and the device's own address, on the screen only. The log still has only counts
  and signal strengths. "Best channel" is worked out from how loud the other networks are, not from how busy they are.
- **One file for each page**, loaded when it opens, and help texts read from the SD card.

## Consequences

- The app no longer needs a free piece of 32 KB, and a download has that memory.
- Other apps that ignore `screen.buffered()`'s answer would flash the same way if they got no buffer. They run with Wi-Fi off, where
  the largest piece is usually bigger. Not changed here.
- Old log rows can hold 17, 18.5, 19.5 or 21 in `tx_set_dbm`; the radio sent with the step below.
- **Not checked on hardware**: how the new drawing looks on the panel, how long a page change takes, the free memory, and
  whether the battery test can tell the settings apart.

## Alternatives considered

- **A smaller buffer** (4 bits a pixel, or half the screen at a time): still needs a large free piece, and takes it from the downloads.
- **Clearing row by row**: less code, but the row that counts the seconds would still blink every second.
- **Taking the buffer before Wi-Fi comes on**: needs changes to how the firmware starts apps, and leaves less for downloads.
