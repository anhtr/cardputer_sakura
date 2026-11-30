"""Tests for firmware/src/system/wifi_list.h: the saved Wi-Fi networks file
(/files_sakura/configs/wifi.json, ADR 0018) and which network to join.

Compiles a small host program with the system C++ compiler, so it runs
without a device. Skipped if no compiler is installed.
"""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Reads commands on stdin, one per line, and answers on stdout:
#   parse <json>        -> "ok <json list>" or "bad"   (list re-serialized)
#   roundtrip <json>    -> serialize(parse(json)) as one line (\n escaped)
#   best <json> <ssid=rssi,...> -> index
#   upsert <json> <ssid> <pass> -> changed flag, then the list
#   remove <json> <ssid> -> changed flag, then the list
PROGRAM = r"""
#include <iostream>
#include <sstream>
#include "wifi_list.h"
using namespace wifi_list;
static std::string dump(const std::vector<Network> &l) {
    std::string s = serialize(l), o;
    for (char c : s) { if (c == '\n') o += ' '; else o += c; }
    return o;
}
int main() {
    std::string line;
    while (std::getline(std::cin, line)) {
        // Fields are separated by a TAB.
        std::vector<std::string> f; std::string cur;
        for (char c : line) { if (c == '\t') { f.push_back(cur); cur.clear(); } else cur += c; }
        f.push_back(cur);
        if (f.size() < 2) { std::cout << "usage\n"; continue; }
        std::vector<Network> l;
        bool ok = parse(f[1], l);
        // As wifi_setup does when the key cannot read password_enc.
        for (auto &n : l) n.locked = n.pass.empty() && !n.passEnc.empty();
        if (f[0] == "parse") { std::cout << (ok ? "ok " + dump(l) : std::string("bad")) << "\n"; }
        else if (f[0] == "best") {
            std::vector<std::string> seen; std::vector<int> rssi;
            std::stringstream ss(f[2]); std::string item;
            while (std::getline(ss, item, ',')) {
                size_t eq = item.find('=');
                seen.push_back(item.substr(0, eq)); rssi.push_back(std::stoi(item.substr(eq + 1)));
            }
            std::cout << best(l, seen, rssi) << "\n";
        } else if (f[0] == "upsert") {
            Network n; n.ssid = f[2]; n.pass = f[3];
            bool ch = upsert(l, n);
            std::cout << ch << " " << dump(l) << "\n";
        } else if (f[0] == "remove") {
            bool ch = remove(l, f[2]);
            std::cout << ch << " " << dump(l) << "\n";
        }
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class WifiList(unittest.TestCase):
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

    def run_cmd(self, *fields):
        out = subprocess.run([self.exe], input="\t".join(fields) + "\n", check=True,
                             capture_output=True, text=True).stdout
        return out.rstrip("\n")

    def networks(self, text):
        out = self.run_cmd("parse", text)
        if out == "bad":
            return None
        return [(n["ssid"], n["password"]) for n in json.loads(out[3:])["networks"]]

    def test_basic(self):
        text = '{"networks": [{"ssid": "Home", "password": "secret"}, {"ssid": "Phone", "password": ""}]}'
        self.assertEqual(self.networks(text), [("Home", "secret"), ("Phone", "")])

    def test_empty(self):
        self.assertEqual(self.networks("{}"), [])
        self.assertEqual(self.networks('{"networks": []}'), [])

    def test_hand_edited(self):
        # Extra keys and values, any order, odd spacing: still loads.
        text = ('{ "version": 1, "networks" : [ {"note": {"a": [1, 2.5e3, null, true]},'
                ' "password":"p", "ssid":"Cafe", "hidden": false } ], "x": "y" }')
        self.assertEqual(self.networks(text), [("Cafe", "p")])

    def test_escapes_and_unicode(self):
        text = r'{"networks": [{"ssid": "Café \"5G\"", "password": "a\\b\/c€😀"}]}'
        self.assertEqual(self.networks(text), [('Café "5G"', "a\\b/c€😀")])

    def test_round_trip_special_characters(self):
        nets = [('quote " back \\ tab \t', "pä$$ é \U0001F600"), ("x", "")]
        text = json.dumps({"networks": [{"ssid": s, "password": p} for s, p in nets]})
        self.assertEqual(self.networks(text), nets)
        # What the firmware writes is valid JSON a computer can read back.
        out = self.run_cmd("parse", text)[3:]
        self.assertEqual([(n["ssid"], n["password"]) for n in json.loads(out)["networks"]], nets)

    def test_drops_empty_and_repeated(self):
        text = ('{"networks": [{"ssid": "", "password": "x"}, {"password": "y"},'
                ' {"ssid": "A", "password": "1"}, {"ssid": "A", "password": "2"}]}')
        self.assertEqual(self.networks(text), [("A", "1")])

    def test_invalid_is_rejected(self):
        for text in ["", "[]", "{", '{"networks": [}', '{"networks": [{"ssid": "A"}]', 'nope',
                     '{"networks": [{"ssid": "A"}]} trailing', '{"networks": {"ssid": "A"}}',
                     '{"networks": [{"ssid": "bad \\q"}]}', '{"networks": [{"ssid": "a\x01b"}]}']:
            self.assertIsNone(self.networks(text), text)

    def test_upsert_and_remove(self):
        base = '{"networks": [{"ssid": "A", "password": "1"}]}'
        ch, rest = self.run_cmd("upsert", base, "B", "2").split(" ", 1)
        self.assertEqual(ch, "1")
        self.assertEqual(json.loads(rest)["networks"][1], {"ssid": "B", "password": "2"})
        self.assertEqual(self.run_cmd("upsert", base, "A", "1").split(" ", 1)[0], "0")
        ch, rest = self.run_cmd("upsert", base, "A", "new").split(" ", 1)
        self.assertEqual((ch, json.loads(rest)["networks"]), ("1", [{"ssid": "A", "password": "new"}]))
        ch, rest = self.run_cmd("remove", base, "A").split(" ", 1)
        self.assertEqual((ch, json.loads(rest)["networks"]), ("1", []))
        self.assertEqual(self.run_cmd("remove", base, "Z").split(" ", 1)[0], "0")

    def test_password_enc(self):
        text = '{"networks": [{"ssid": "A", "password_enc": "v1:xyz"}, {"ssid": "B", "password": "p"}]}'
        out = json.loads(self.run_cmd("parse", text)[3:])["networks"]
        # Kept as it is (the device decrypts it), and plain stays plain.
        self.assertEqual(out, [{"ssid": "A", "password_enc": "v1:xyz"}, {"ssid": "B", "password": "p"}])

    def test_typed_password_unlocks_locked_entry(self):
        text = '{"networks": [{"ssid": "A", "password_enc": "v1:xyz"}]}'
        ch, rest = self.run_cmd("upsert", text, "A", "").split(" ", 1)
        self.assertEqual(ch, "1")  # even the same (empty) password: it was locked
        self.assertEqual(json.loads(rest)["networks"], [{"ssid": "A", "password": ""}])

    def test_best_skips_locked(self):
        saved = ('{"networks": [{"ssid": "Home", "password_enc": "v1:x"},'
                 ' {"ssid": "Phone", "password": "p"}]}')
        self.assertEqual(self.run_cmd("best", saved, "Home=-30,Phone=-80"), "1")
        self.assertEqual(self.run_cmd("best", saved, "Home=-30"), "-1")

    def test_best_is_strongest_saved(self):
        saved = '{"networks": [{"ssid": "Home", "password": ""}, {"ssid": "Phone", "password": ""}]}'
        self.assertEqual(self.run_cmd("best", saved, "Other=-30,Home=-80,Phone=-60"), "1")
        self.assertEqual(self.run_cmd("best", saved, "Home=-50,Phone=-60"), "0")
        self.assertEqual(self.run_cmd("best", saved, "Other=-30"), "-1")


if __name__ == "__main__":
    unittest.main()
