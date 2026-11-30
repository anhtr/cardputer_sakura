"""Tests for firmware/src/system/secret_format.h: the device passphrase's
file formats (ADR 0019). The AES-GCM and PBKDF2 calls themselves run only on
the device (mbedtls); here the envelope layout is checked against Python's
own AES-GCM when the `cryptography` package is installed.

Compiles a small host program with the system C++ compiler. Skipped if no
compiler is installed.
"""
import base64
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest

try:
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
except ImportError:  # optional
    AESGCM = None

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Commands on stdin, hex in and out so any bytes survive:
#   b64 <hex>          -> base64
#   unb64 <text-hex>   -> hex, or "bad"
#   unpack <text-hex>  -> nonce-hex cipher-hex tag-hex, or "bad"
#   passfile <text-hex>-> iterations salt-hex check, or "bad"
#   writepass <iter> <salt-hex> <check> -> serialized file as hex
PROGRAM = r"""
#include <iostream>
#include <sstream>
#include "secret_format.h"
using namespace secret_format;
static std::string unhex(const std::string &h) {
    std::string o;
    for (size_t i = 0; i + 1 < h.size(); i += 2) o += (char)std::stoi(h.substr(i, 2), nullptr, 16);
    return o;
}
static std::string hex(const std::string &s) {
    static const char *d = "0123456789abcdef";
    std::string o;
    for (unsigned char c : s) { o += d[c >> 4]; o += d[c & 15]; }
    return o;
}
int main() {
    std::string cmd, a, b, c;
    std::string line;
    while (std::getline(std::cin, line)) {
        std::istringstream in(line);
        in >> cmd >> a;
        if (cmd == "b64") std::cout << base64(unhex(a)) << "\n";
        else if (cmd == "unb64") { std::string o; std::cout << (unbase64(unhex(a), o) ? hex(o) : "bad") << "\n"; }
        else if (cmd == "unpack") {
            std::string n, ci, t;
            if (unpack(unhex(a), n, ci, t)) std::cout << hex(n) << " " << hex(ci) << " " << hex(t) << "\n";
            else std::cout << "bad\n";
        } else if (cmd == "passfile") {
            PassFile f;
            if (parse(unhex(a), f)) std::cout << f.iterations << " " << hex(f.salt) << " " << f.check << "\n";
            else std::cout << "bad\n";
        } else if (cmd == "writepass") {
            in >> b >> c;
            PassFile f; f.iterations = std::stoul(a); f.salt = unhex(b); f.check = c;
            std::cout << hex(serialize(f)) << "\n";
        }
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class SecretFormat(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        src = os.path.join(cls.tmp.name, "t.cpp")
        cls.exe = os.path.join(cls.tmp.name, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++11", "-I", os.path.join(ROOT, "firmware", "src", "system"),
                        src, "-o", cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def ask(self, *words):
        out = subprocess.run([self.exe], input=" ".join(words) + "\n", check=True,
                             capture_output=True, text=True).stdout
        return out.strip()

    def test_base64_matches_python(self):
        for n in range(1, 40):  # every padding case
            data = os.urandom(n)
            self.assertEqual(self.ask("b64", data.hex()), base64.b64encode(data).decode())
            self.assertEqual(self.ask("unb64", base64.b64encode(data).hex()), data.hex())

    def test_unbase64_is_strict(self):
        for bad in ["abc", "ab=c", "a===", "ab c", "abc!", "====", "a=b="]:
            self.assertEqual(self.ask("unb64", bad.encode().hex()), "bad", bad)

    def envelope(self, nonce, cipher_and_tag):
        return "v1:" + base64.b64encode(nonce + cipher_and_tag).decode()

    def test_unpack(self):
        nonce, ct, tag = os.urandom(12), os.urandom(5), os.urandom(16)
        out = self.ask("unpack", self.envelope(nonce, ct + tag).encode().hex())
        self.assertEqual(out.split(), [nonce.hex(), ct.hex(), tag.hex()])
        # Empty secret: nonce and tag only.
        out = self.ask("unpack", self.envelope(nonce, tag).encode().hex())
        self.assertEqual(out.split(), [nonce.hex(), tag.hex()])
        for bad in ["v2:" + base64.b64encode(os.urandom(40)).decode(), "v1:" + base64.b64encode(os.urandom(27)).decode(),
                    "plain", "v1:not base64!"]:
            self.assertEqual(self.ask("unpack", bad.encode().hex()), "bad", bad)

    @unittest.skipUnless(AESGCM, "cryptography not installed")
    def test_layout_is_standard_aes_gcm(self):
        # What the device writes is nonce + ciphertext + tag, which is exactly
        # what standard AES-GCM produces, so a computer can decrypt it with
        # the passphrase (PBKDF2-HMAC-SHA256, salt from passphrase.json).
        key = hashlib.pbkdf2_hmac("sha256", b"correct horse", b"0123456789abcdef", 1000, 32)
        nonce = os.urandom(12)
        sealed = AESGCM(key).encrypt(nonce, b"hunter2", None)
        nonce_h, ct_h, tag_h = self.ask("unpack", self.envelope(nonce, sealed).encode().hex()).split()
        self.assertEqual(AESGCM(key).decrypt(bytes.fromhex(nonce_h),
                                             bytes.fromhex(ct_h) + bytes.fromhex(tag_h), None), b"hunter2")

    def test_passphrase_file_round_trip(self):
        salt = os.urandom(16)
        check = "v1:" + base64.b64encode(os.urandom(40)).decode()
        text = bytes.fromhex(self.ask("writepass", "60000", salt.hex(), check)).decode()
        doc = json.loads(text)
        self.assertEqual(doc, {"kdf": "pbkdf2-sha256", "iterations": 60000,
                               "salt": base64.b64encode(salt).decode(), "check": check})
        self.assertEqual(self.ask("passfile", text.encode().hex()).split(), ["60000", salt.hex(), check])

    def test_passphrase_file_rejects(self):
        good = {"kdf": "pbkdf2-sha256", "iterations": 60000,
                "salt": base64.b64encode(b"0123456789abcdef").decode(), "check": "v1:AAAA"}
        self.assertNotEqual(self.ask("passfile", json.dumps(good).encode().hex()), "bad")
        for change in [{"kdf": "md5"}, {"iterations": 10}, {"iterations": -5}, {"iterations": 1.5},
                       {"salt": "short=="}, {"salt": "not base64"}, {"check": "plain"}]:
            doc = dict(good, **change)
            self.assertEqual(self.ask("passfile", json.dumps(doc).encode().hex()), "bad", change)
        for key in good:
            doc = {k: v for k, v in good.items() if k != key}
            self.assertEqual(self.ask("passfile", json.dumps(doc).encode().hex()), "bad", key)
        self.assertEqual(self.ask("passfile", b"{} x".hex()), "bad")


if __name__ == "__main__":
    unittest.main()
