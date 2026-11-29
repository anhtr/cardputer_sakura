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
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

PROGRAM = r"""
#include <stdio.h>
#include "memory_policy.h"
int main() {
    const size_t cases[] = {0, 70 * 1024, 109 * 1024, 110 * 1024, 190 * 1024,
                            270 * 1024, 400 * 1024};
    for (size_t f : cases) printf("%zu %zu\n", f, memory_policy::appLimit(f));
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
        cls.limit = {int(a): int(b) for a, b in (l.split() for l in out.splitlines())}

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


if __name__ == "__main__":
    unittest.main()
