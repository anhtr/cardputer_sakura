#include "crypto_core.h"

#include <mbedtls/aes.h>
#include <mbedtls/md.h>
#include <sodium.h>
#include <string.h>

namespace crypto_core {

namespace {

// libsodium's form of the secret key: the seed, then the public key.
struct SecretKey {
    uint8_t sk[crypto_sign_ed25519_SECRETKEYBYTES];
    uint8_t pub[kPublic];
    bool ok;
    explicit SecretKey(const uint8_t *seed) { ok = crypto_sign_ed25519_seed_keypair(pub, sk, seed) == 0; }
    ~SecretKey() { sodium_memzero(sk, sizeof(sk)); }
};

const mbedtls_md_info_t *sha() { return mbedtls_md_info_from_type(MBEDTLS_MD_SHA256); }

}  // namespace

void sha256(const uint8_t *data, size_t len, uint8_t out[kHash]) { mbedtls_md(sha(), data, len, out); }

bool hmac(const uint8_t *key, size_t keyLen, const uint8_t *data, size_t len, uint8_t out[kHash]) {
    return mbedtls_md_hmac(sha(), key, keyLen, data, len, out) == 0;
}

bool aes(const uint8_t key[kAesKey], bool decrypt, const uint8_t *in, size_t len, uint8_t *out) {
    if (len % kAesBlock) return false;
    mbedtls_aes_context c;
    mbedtls_aes_init(&c);
    int rc = decrypt ? mbedtls_aes_setkey_dec(&c, key, kAesKey * 8) : mbedtls_aes_setkey_enc(&c, key, kAesKey * 8);
    for (size_t i = 0; rc == 0 && i < len; i += kAesBlock)
        rc = mbedtls_aes_crypt_ecb(&c, decrypt ? MBEDTLS_AES_DECRYPT : MBEDTLS_AES_ENCRYPT, in + i, out + i);
    mbedtls_aes_free(&c);
    return rc == 0;
}

bool publicKey(const uint8_t seed[kSeed], uint8_t pub[kPublic]) {
    SecretKey k(seed);
    if (k.ok) memcpy(pub, k.pub, kPublic);
    return k.ok;
}

bool sign(const uint8_t seed[kSeed], const uint8_t *data, size_t len, uint8_t sig[kSignature]) {
    SecretKey k(seed);
    return k.ok && crypto_sign_ed25519_detached(sig, nullptr, data, len, k.sk) == 0;
}

bool verify(const uint8_t pub[kPublic], const uint8_t *data, size_t len, const uint8_t sig[kSignature]) {
    return crypto_sign_ed25519_verify_detached(sig, data, len, pub) == 0;
}

bool shared(const uint8_t seed[kSeed], const uint8_t pub[kPublic], uint8_t out[kShared]) {
    uint8_t theirs[crypto_scalarmult_curve25519_BYTES], mine[crypto_scalarmult_curve25519_SCALARBYTES];
    if (crypto_sign_ed25519_pk_to_curve25519(theirs, pub) != 0) return false;
    SecretKey k(seed);
    bool ok = k.ok && crypto_sign_ed25519_sk_to_curve25519(mine, k.sk) == 0 &&
              crypto_scalarmult_curve25519(out, mine, theirs) == 0;
    sodium_memzero(mine, sizeof(mine));
    return ok;
}

}  // namespace crypto_core
