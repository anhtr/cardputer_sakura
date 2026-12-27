# 0042. Microphone for apps

- **Status:** Accepted
- **Date:** 2026-12-27

## Context

The owner asked for a Mic Lab for the built-in microphone, like the other Labs
(ADR 0032 to 0039): settings to tune, raw and interpreted readings, and short
recordings that can be played back and erased inside the app. It is the input half
of issue #53.

**The hardware**, from the schematic on M5Stack's
[Cardputer-Adv page](https://docs.m5stack.com/en/core/Cardputer-Adv):

- One analog microphone, MSM381A3729H9BPC, on the only analog input of the ES8311 audio
  codec. Its [datasheet](https://uploadcdn.oneyac.com/attachments/files/brand_pdf/memsensing/9B/12/MEMSensing-MSM381A3729H9BPC.pdf)
  gives -38 dBV (1 dB either way) at 94 dB SPL, and distortion from 123 dB SPL.
- **The 3.5 mm port is an output only.** Its tip and ring both come from the codec's
  output, the rest is ground, and nothing leads to the input. M5Stack's product picture
  says so too. Plugging something in switches the speaker's amplifier off in hardware; no pin
  tells the firmware.
- The codec is at I2C 0x18 (G8/G9, shared with the keyboard and the motion sensor), its
  samples come in on G46, and its clocks are G41 and G43. **The speaker uses the same two
  clock pins.**

**The codec** ([user guide](https://files.waveshare.com/wiki/common/ES8311.user.Guide.pdf),
[datasheet](https://files.waveshare.com/wiki/common/ES8311.DS.pdf)) has an amplifier, two digital
gains, an automatic gain, a noise gate, a high-pass filter and low power modes.
M5Unified's `M5.Mic` sets one fixed gain and offers none of these.

## Decision

- **New app functions** (`docs/APP_API.md`): `mic.start/stop/pause/set/settings/status/level/
  wave/spectrum/tone/registers/record/clips/envelope/play/erase/erase_all`. They live in
  `firmware/src/app/mic_lab.*`, called from `api.cpp`. The register values, the levels, the
  spectrum and the file format are in `mic_logic.h`, host-tested.
- **Our own I2S input** (ESP-IDF's driver) instead of `M5.Mic`, which always runs a filter of
  its own over the samples (about 40 Hz at 16 kHz, 120 Hz at 48 kHz). That would hide
  what the codec's low cut does, and "raw" would not be raw.
- **Off until an app asks, off again when it exits.** `api::cleanup()` calls
  `mic_lab::restore()`: the input stops, the codec's input is powered down and its registers go
  back to what they were. Turning the power off does the same.
- **Speaker or microphone, never both.** A clip or a beep stops the microphone and starts it again
  afterwards. It needs about a second to come back. While a clip is recorded or played,
  `sound.tone()` does nothing.
- **Only `mic.record()` saves sound**: at most 10 s a clip, as WAV files in `/mic_clips` on the
  SD card. That is outside `/files_sakura`, so **file sync never uploads them** (ADR 0025). The event log's
  `mic` and `mic_clip` rows hold settings, lengths and sample rates, never what was heard. Mic Lab's own
  log holds levels, and is synced.
- **Erasing is limited to those files.** Only names the recorder makes (`b<boot>_<number>.wav`) are accepted,
  and erasing all is a function of its own, so that a missing name can't do it. The app asks first.
- **Loudness is calculated**: dB SPL = dBFS + 132 - gains, from the microphone's -38 dBV at 94 dB and
  the codec's full scale of 1 V. The app says "about" and has a MATCH setting for a
  real meter. With automatic gain on it shows none, because the codec doesn't say what gain it uses.
- **Volume:** Mic Lab plays at 80% of the speaker's range at most, because issue #53 warns that full
  volume can damage it. `sound.volume()` stays as it is for every app.
- **Memory:** about 23 KB while the microphone runs (16 KB of it lets the app or the SD card be slow
  for half a second at 16 kHz). Playing a clip uses what the input gave back, so it can't fail
  halfway for lack of memory, and neither can going back to the microphone.
- **The simulator** keeps the files an app writes in temporary files, so that they no longer count as the
  app's memory: on the device they are on the SD card.

## Consequences

- Apps can listen while they are open. Apps come only from this repo, so review is what keeps one
  from recording unasked; the event log shows every start and every clip.
- Clips stay on the SD card until erased, also after an app update. Anyone with the card can play them.
- Whether others have to agree to being recorded depends on the place; that was not looked into.
  The app reminds the user to ask.
- **Not checked on hardware.** All of this was run against a model of the codec, the driver and the
  speaker written from their documents. To check on the device: the microphone starts within about 2 s
  after power-on; LOST stays 0 on every page and while recording at 48 kHz; the loudness is
  plausible next to a phone's meter; a clip sounds right and without gaps; the microphone comes back after a
  clip and after a beep.
- Two values are guesses until then: that a SCALE of 24 dB adds nothing, and that the codec
  captures only once its analog part is switched on while the clock runs. M5Unified does the latter for
  another board with this codec, so the firmware does it too.

## Alternatives considered

- **`M5.Mic`**: less code, but filtered samples and one gain.
- **No recorder**: the safest for privacy, but the owner wants to hear what a setting does.
- **Clips in the app's own folder**: they would be uploaded to GitHub.
- **Playing live through the speaker**: the shared clock pins rule it out with these drivers, and it would
  howl.
