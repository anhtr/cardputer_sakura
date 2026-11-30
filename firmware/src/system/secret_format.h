// File formats for the device passphrase (secrets.h, ADR 0019). PROTECTED:
// see CLAUDE.md. Plain C++ (no Arduino, no crypto), so tests/test_secrets.py
// runs it on the host; the encryption itself is in secrets.cpp.
//
// An encrypted secret is a string:
//   "v1:" + base64(nonce[12] + ciphertext + tag[16])     (AES-256-GCM)
//
// /files_sakura/configs/passphrase.json holds what is needed to check a
// typed passphrase and turn it into the key, never the key itself:
//   {"kdf": "pbkdf2-sha256", "iterations": 60000,
//    "salt": "<base64 of 16 random bytes>", "check": "v1:..."}
// "check" is a fixed text encrypted with the key: it decrypts only with the
// right passphrase.
#pragma once
#include <stdint.h>

#include <string>

#include "json_lite.h"

namespace secret_format {

constexpr const char *kPrefix    = "v1:";
constexpr size_t kNonceLen       = 12;
constexpr size_t kTagLen         = 16;
constexpr size_t kKeyLen         = 32;
constexpr size_t kSaltLen        = 16;
constexpr const char *kCheckText = "sakura device passphrase";

inline std::string base64(const std::string &in) {
    static const char *t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    size_t i = 0;
    for (; i + 2 < in.size(); i += 3) {
        uint32_t v = ((uint8_t)in[i] << 16) | ((uint8_t)in[i + 1] << 8) | (uint8_t)in[i + 2];
        out += t[v >> 18];
        out += t[(v >> 12) & 63];
        out += t[(v >> 6) & 63];
        out += t[v & 63];
    }
    if (i + 1 == in.size()) {
        uint32_t v = (uint8_t)in[i] << 16;
        out += t[v >> 18];
        out += t[(v >> 12) & 63];
        out += "==";
    } else if (i + 2 == in.size()) {
        uint32_t v = ((uint8_t)in[i] << 16) | ((uint8_t)in[i + 1] << 8);
        out += t[v >> 18];
        out += t[(v >> 12) & 63];
        out += t[(v >> 6) & 63];
        out += '=';
    }
    return out;
}

// Strict: padding required, no whitespace. False on anything else.
inline bool unbase64(const std::string &in, std::string &out) {
    out.clear();
    if (in.size() % 4) return false;
    auto val = [](char c) -> int {
        if (c >= 'A' && c <= 'Z') return c - 'A';
        if (c >= 'a' && c <= 'z') return c - 'a' + 26;
        if (c >= '0' && c <= '9') return c - '0' + 52;
        if (c == '+') return 62;
        if (c == '/') return 63;
        return -1;
    };
    for (size_t i = 0; i < in.size(); i += 4) {
        int a = val(in[i]), b = val(in[i + 1]);
        if (a < 0 || b < 0) return false;
        bool last = i + 4 == in.size();
        bool p2 = last && in[i + 2] == '=', p3 = last && in[i + 3] == '=';
        if (p2 && !p3) return false;
        int c = p2 ? 0 : val(in[i + 2]);
        int d = p3 ? 0 : val(in[i + 3]);
        if (c < 0 || d < 0) return false;
        uint32_t v = (a << 18) | (b << 12) | (c << 6) | d;
        out += (char)(v >> 16);
        if (!p2) out += (char)((v >> 8) & 255);
        if (!p3) out += (char)(v & 255);
    }
    return true;
}

inline bool isEnvelope(const std::string &s) { return s.compare(0, 3, kPrefix) == 0; }

inline std::string pack(const std::string &nonce, const std::string &cipherAndTag) {
    return std::string(kPrefix) + base64(nonce + cipherAndTag);
}

// Splits "v1:..." into nonce, ciphertext and tag. False if it is not one.
inline bool unpack(const std::string &env, std::string &nonce, std::string &cipher,
                   std::string &tag) {
    if (!isEnvelope(env)) return false;
    std::string raw;
    if (!unbase64(env.substr(3), raw) || raw.size() < kNonceLen + kTagLen) return false;
    nonce  = raw.substr(0, kNonceLen);
    cipher = raw.substr(kNonceLen, raw.size() - kNonceLen - kTagLen);
    tag    = raw.substr(raw.size() - kTagLen);
    return true;
}

struct PassFile {
    uint32_t iterations = 0;
    std::string salt;   // raw bytes
    std::string check;  // envelope
};

inline std::string serialize(const PassFile &f) {
    std::string out = "{\n  \"kdf\": \"pbkdf2-sha256\",\n  \"iterations\": ";
    out += std::to_string(f.iterations);
    out += ",\n  \"salt\": ";
    json_lite::quote(out, base64(f.salt));
    out += ",\n  \"check\": ";
    json_lite::quote(out, f.check);
    out += "\n}\n";
    return out;
}

// False unless every field is there and sane (only "pbkdf2-sha256").
inline bool parse(const std::string &text, PassFile &f) {
    f = PassFile();
    json_lite::Parser p(text);
    std::string kdf, salt;
    bool haveIter = false;
    if (!p.eat('{')) return false;
    if (!p.eat('}')) {
        do {
            std::string k;
            if (!p.str(k) || !p.eat(':')) return false;
            p.ws();
            if (k == "kdf") {
                if (!p.str(kdf)) return false;
            } else if (k == "salt") {
                if (!p.str(salt)) return false;
            } else if (k == "check") {
                if (!p.str(f.check)) return false;
            } else if (k == "iterations") {
                size_t start = p.i;
                if (!p.skip()) return false;
                std::string num = p.s.substr(start, p.i - start);
                if (num.empty() || num.size() > 9) return false;
                for (char c : num)
                    if (c < '0' || c > '9') return false;
                f.iterations = (uint32_t)std::stoul(num);
                haveIter     = true;
            } else if (!p.skip()) {
                return false;
            }
        } while (p.eat(','));
        if (!p.eat('}')) return false;
    }
    p.ws();
    if (p.i != text.size()) return false;
    if (kdf != "pbkdf2-sha256" || !haveIter || f.iterations < 1000) return false;
    if (!unbase64(salt, f.salt) || f.salt.size() < 8) return false;
    return isEnvelope(f.check);
}

}  // namespace secret_format
