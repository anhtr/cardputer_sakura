#include "app_keys.h"

#include <Arduino.h>
#include <Preferences.h>
#include <esp_random.h>
#include <string.h>

#include "crypto_core.h"
#include "lora_lab.h"

namespace app_keys {

namespace {

constexpr const char *kSpace = "app_keys";

// Bytes that are wiped when they go.
template <size_t N>
struct Wiped {
    uint8_t b[N];
    ~Wiped() {
        volatile uint8_t *p = b;
        for (size_t i = 0; i < N; i++) p[i] = 0;
    }
};
using Seed = Wiped<crypto_core::kSeed>;

// NVS names hold 15 characters and an app's folder may be longer, so the name
// is made from its hash.
String nvsName(const char *app) {
    uint8_t h[crypto_core::kHash];
    crypto_core::sha256((const uint8_t *)app, strlen(app), h);
    char name[15];
    for (int i = 0; i < 7; i++) snprintf(name + 2 * i, 3, "%02x", h[i]);
    return name;
}

bool load(const char *app, Seed &s) {
    Preferences p;
    if (!p.begin(kSpace, true)) return false;  // no app has a key yet
    bool ok = p.getBytes(nvsName(app).c_str(), s.b, sizeof(s.b)) == sizeof(s.b);
    p.end();
    return ok;
}

}  // namespace

bool publicKey(const char *app, uint8_t pub[32]) {
    Seed s;
    return load(app, s) && crypto_core::publicKey(s.b, pub);
}

bool create(const char *app, uint8_t pub[32], const char *&err) {
    Wiped<32 + 64> mix;  // the radio's noise, then the chip's own numbers
    if (!lora_lab::noise(mix.b, 32, err)) return false;
    esp_fill_random(mix.b + 32, 64);
    Seed s;
    crypto_core::sha256(mix.b, sizeof(mix.b), s.b);
    err = "not saved";
    if (!crypto_core::publicKey(s.b, pub)) return false;
    Preferences p;
    if (!p.begin(kSpace, false)) return false;
    bool ok = p.putBytes(nvsName(app).c_str(), s.b, sizeof(s.b)) == sizeof(s.b);
    p.end();
    return ok;
}

bool sign(const char *app, const uint8_t *data, size_t len, uint8_t sig[64]) {
    Seed s;
    return load(app, s) && crypto_core::sign(s.b, data, len, sig);
}

bool shared(const char *app, const uint8_t pub[32], uint8_t out[32]) {
    Seed s;
    return load(app, s) && crypto_core::shared(s.b, pub, out);
}

}  // namespace app_keys
