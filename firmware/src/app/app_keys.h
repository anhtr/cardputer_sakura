// A key pair of its own for each app that asks for one (ADR 0051), such as
// apps/meshcore's identity on the mesh.
//
// The secret half stays in the device's flash (NVS "app_keys"): never on the
// SD card, so never synced (ADR 0025), and apps can use it but not read it. Erasing
// the flash loses it.
#pragma once

#include <stddef.h>
#include <stdint.h>

namespace app_keys {

// The public key of `app` (its folder name); false if it has none.
bool publicKey(const char *app, uint8_t pub[32]);

// Makes a new key pair for `app`, in place of the one it had. The chip's random
// numbers are only good enough for a key while a radio feeds them noise, and an
// app may run with Wi-Fi off, so this needs lora_lab started: about 0.4 s of the LoRa
// radio's own noise goes in.
bool create(const char *app, uint8_t pub[32], const char *&err);

bool sign(const char *app, const uint8_t *data, size_t len, uint8_t sig[64]);
bool shared(const char *app, const uint8_t pub[32], uint8_t out[32]);

}  // namespace app_keys
