"""Tests for firmware/src/app/led_timing.h (the bit times of led.timing, ADR 0043),
compiled and run on the host. Skipped if no compiler is installed."""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Reads four times a line; prints what is used, or "no".
PROGRAM = r"""
#include <stdio.h>
#include "led_timing.h"
int main() {
    long ns[4];
    while (scanf("%ld %ld %ld %ld", ns, ns + 1, ns + 2, ns + 3) == 4) {
        led_lab::Timing t = led_lab::kDefaultTiming;
        if (!led_lab::roundTiming(ns, t)) printf("no%s\n", t == led_lab::kDefaultTiming ? "" : " changed");
        else printf("%u %u %u %u\n", t.ns[0], t.ns[1], t.ns[2], t.ns[3]);
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class LedTimingTest(unittest.TestCase):
    def test_rounding_and_range(self):
        cases = [
            ("300 900 900 300", "300 900 900 300"),
            ("225 1000 575 580", "225 1000 575 575"),
            ("312 313 337 338", "300 325 325 350"),
            ("50 5000 50 5000", "50 5000 50 5000"),
            ("49 900 900 300", "no"),
            ("300 900 900 5001", "no"),
            ("300 -900 900 300", "no"),
        ]
        with tempfile.TemporaryDirectory() as d:
            src, exe = os.path.join(d, "t.cpp"), os.path.join(d, "t")
            with open(src, "w") as f:
                f.write(PROGRAM)
            subprocess.run([CXX, "-std=c++17", "-Wall", "-Werror", "-I", os.path.join(ROOT, "firmware/src/app"),
                            "-o", exe, src], check=True)
            out = subprocess.run([exe], input="\n".join(c[0] for c in cases), text=True, capture_output=True, check=True)
        self.assertEqual(out.stdout.splitlines(), [c[1] for c in cases])


if __name__ == "__main__":
    unittest.main()
