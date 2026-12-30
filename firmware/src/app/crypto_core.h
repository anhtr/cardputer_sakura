// The cryptography apps can use (ADR 0051): plain functions on bytes, no
// hardware and no Arduino, so they also build on a computer, where they were
// checked against MeshCore's own code. The secret key they work with is kept
// by app_keys.h.
//
// SHA-256, HMAC and AES come from Mbed TLS, Ed25519 and X25519 from libsodium;
// both are part of the Arduino framework.
#pragma once

#include <stddef.h>
#include <stdint.h>

namespace crypto_core {

constexpr size_t kHash = 32, kPublic = 32, kSeed = 32, kSignature = 64, kShared = 32;
constexpr size_t kAesKey = 16, kAesBlock = 16;

void sha256(const uint8_t *data, size_t len, uint8_t out[kHash]);
// HMAC-SHA256.
bool hmac(const uint8_t *key, size_t keyLen, const uint8_t *data, size_t len, uint8_t out[kHash]);
// AES-128 of `len` bytes, a multiple of 16, each block on its own (ECB). `out`
// may be `in`.
bool aes(const uint8_t key[kAesKey], bool decrypt, const uint8_t *in, size_t len, uint8_t *out);

// Ed25519 (RFC 8032). The seed is the secret key; everything else follows from it.
bool publicKey(const uint8_t seed[kSeed], uint8_t pub[kPublic]);
bool sign(const uint8_t seed[kSeed], const uint8_t *data, size_t len, uint8_t sig[kSignature]);
bool verify(const uint8_t pub[kPublic], const uint8_t *data, size_t len, const uint8_t sig[kSignature]);
// The secret two key pairs share: X25519 on the same keys, turned into its
// form. False when `pub` is no good key.
bool shared(const uint8_t seed[kSeed], const uint8_t pub[kPublic], uint8_t out[kShared]);

}  // namespace crypto_core
