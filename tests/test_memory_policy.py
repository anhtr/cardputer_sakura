"""Tests for firmware/src/runtime/memory_policy.h (the RAM each Lua app gets).

Compiles a tiny host program with the system C++ compiler, so it runs without
a device. Skipped if no compiler is installed.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
NONE, WIFI, HTTPS = 0, 1, 2
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

PROGRAM = r"""
#include <stdio.h>
#include "memory_policy.h"
using memory_policy::Network;
int main() {
    const size_t cases[] = {0, 24 * 1024, 63 * 1024, 64 * 1024, 70 * 1024, 109 * 1024,
                            110 * 1024, 190 * 1024, 270 * 1024, 400 * 1024};
    const Network nets[] = {Network::None, Network::Wifi, Network::Https};
    for (int n = 0; n < 3; n++)
        for (size_t f : cases) printf("%d %zu %zu\n", n, f, memory_policy::appLimit(f, nets[n]));
    const char *names[] = {"none", "wifi", "https", "https\n", " wifi\r\n", "WIFI", "httpsx", "", "http"};
    for (const char *s : names) printf("parse %d\n", (int)memory_policy::parseNetwork(s));
    printf("parse %d\n", (int)memory_policy::parseNetwork(nullptr));
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class AppLimit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        src = os.path.join(cls.tmp.name, "t.cpp")
        exe = os.path.join(cls.tmp.name, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++11", "-I", os.path.join(ROOT, "firmware", "src", "runtime"),
                        src, "-o", exe], check=True)
        out = subprocess.run([exe], check=True, capture_output=True, text=True).stdout
        lines = out.splitlines()
        cls.parsed = [int(l.split()[1]) for l in lines if l.startswith("parse ")]
        cls.limits = {}
        for l in lines:
            if not l.startswith("parse "):
                n, f, lim = (int(x) for x in l.split())
                cls.limits[(n, f)] = lim
        cls.limit = {f: lim for (n, f), lim in cls.limits.items() if n == HTTPS}

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_too_little_memory_refuses(self):
        self.assertEqual(self.limit[0], 0)
        self.assertEqual(self.limit[70 * 1024], 0)
        self.assertEqual(self.limit[109 * 1024], 0)  # 39 KB left: under the 40 KB minimum

    def test_keeps_the_reserve(self):
        self.assertEqual(self.limit[110 * 1024], 40 * 1024)
        self.assertEqual(self.limit[190 * 1024], 120 * 1024)  # the usual case

    def test_capped(self):
        self.assertEqual(self.limit[270 * 1024], 200 * 1024)
        self.assertEqual(self.limit[400 * 1024], 200 * 1024)


    def test_less_reserve_without_https(self):
        # 190 KB free: HTTPS keeps 70 KB, Wi-Fi only 32 KB, no network 24 KB.
        self.assertEqual(self.limits[(WIFI, 190 * 1024)], 158 * 1024)
        self.assertEqual(self.limits[(NONE, 190 * 1024)], 166 * 1024)
        self.assertEqual(self.limits[(NONE, 64 * 1024)], 40 * 1024)
        self.assertEqual(self.limits[(NONE, 63 * 1024)], 0)  # under the minimum
        self.assertEqual(self.limits[(NONE, 24 * 1024)], 0)

    def test_every_level_keeps_a_cushion_and_cap(self):
        for n in (NONE, WIFI, HTTPS):
            self.assertEqual(self.limits[(n, 0)], 0)
            self.assertEqual(self.limits[(n, 400 * 1024)], 200 * 1024)
            for (m, f), lim in self.limits.items():
                if m == n and lim:
                    self.assertGreaterEqual(f - lim, 24 * 1024)

    def test_more_network_never_gets_more_memory(self):
        for (n, f), lim in self.limits.items():
            if n > NONE:
                self.assertLessEqual(lim, self.limits[(n - 1, f)])

    def test_parse_network(self):
        # none, wifi, https, https\n, " wifi\r\n", WIFI (case: packer writes
        # lowercase), httpsx, "", http, NULL
        self.assertEqual(self.parsed, [NONE, WIFI, HTTPS, HTTPS, WIFI, NONE, NONE, NONE, NONE, NONE])


FLOOR_PROGRAM = r"""
#include <stdio.h>
#include "memory_policy.h"
using namespace memory_policy;
int main() {
    int measured = 0;
    size_t heap  = 100 * 1024;
    auto free    = [&] { measured++; return heap; };
    auto take    = [&](FreeFloor &f, size_t n) {
        if (!f.allows(n, free)) return false;
        heap -= n + kBlockCost;
        return true;
    };
    // Small blocks until it refuses.
    FreeFloor a;
    int blocks = 0;
    while (take(a, 40)) blocks++;
    printf("small left=%zu blocks=%d measured=%d\n", heap, blocks, measured);
    // Freed memory can be had again.
    heap += 10 * 1024;
    printf("again %d\n", take(a, 40));
    // One big block: only if 16 KB stay free after it.
    FreeFloor b;
    heap = 48 * 1024;
    printf("big %d %d\n", take(b, 32 * 1024), take(b, 32 * 1024 - kBlockCost));
    // Something else takes the heap: noticed within the next KB.
    FreeFloor c;
    heap = 100 * 1024;
    take(c, 40);
    heap  = 10 * 1024;
    int n = 0;
    while (take(c, 40)) n++;
    printf("others %d\n", n * 56 <= 1024);
    FreeFloor d;
    heap = 100;
    printf("empty %d\n", take(d, 1));
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class LeavesMemoryFree(unittest.TestCase):
    """An app never takes the last 16 KB of the heap (ADR 0037)."""

    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as tmp:
            src, exe = os.path.join(tmp, "f.cpp"), os.path.join(tmp, "f")
            with open(src, "w") as f:
                f.write(FLOOR_PROGRAM)
            subprocess.run([CXX, "-std=c++17", "-I", os.path.join(ROOT, "firmware/src/runtime"), src, "-o", exe],
                           check=True)
            out = subprocess.run([exe], check=True, capture_output=True, text=True).stdout
        cls.out = dict(line.split(" ", 1) for line in out.splitlines())

    def test_small_blocks_stop_at_the_floor(self):
        v = dict(x.split("=") for x in self.out["small"].split())
        self.assertGreaterEqual(int(v["left"]), 16 * 1024)
        self.assertLess(int(v["left"]), 16 * 1024 + 56)
        self.assertLess(int(v["measured"]), int(v["blocks"]) / 10)  # not at every block

    def test_freed_memory_can_be_had_again(self):
        self.assertEqual(self.out["again"], "1")

    def test_a_big_block_must_leave_the_floor(self):
        self.assertEqual(self.out["big"], "0 1")

    def test_notices_what_others_take(self):
        self.assertEqual(self.out["others"], "1")

    def test_nearly_empty_heap(self):
        self.assertEqual(self.out["empty"], "0")

if __name__ == "__main__":
    unittest.main()
