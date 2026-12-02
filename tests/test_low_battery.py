"""Tests for firmware/src/app/low_battery_logic.h: when the device warns about
a low battery and when it turns itself off (ADR 0026).

Compiles a small host program with the system C++ compiler, so it runs
without a device. Skipped if no compiler is installed.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SRC = os.path.join(ROOT, "firmware", "src")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Each input line: "<seconds> <mV> <charging 0/1> <no battery 0/1>".
# Prints the level after each: ok, warn or off.
PROGRAM = r"""
#include <iostream>
#include "app/low_battery_logic.h"
using namespace low_battery;
int main() {
    Logic l;
    double s, mv; int ch, nb;
    while (std::cin >> s >> mv >> ch >> nb) {
        Level v = l.update((uint32_t)(s * 1000), (float)mv, ch, nb);
        std::cout << (v == Level::Ok ? "ok" : v == Level::Warn ? "warn" : "off") << "\n";
    }
}
"""


@unittest.skipIf(CXX is None, "no C++ compiler")
class LowBatteryTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        src = os.path.join(cls.tmp, "t.cpp")
        cls.exe = os.path.join(cls.tmp, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++17", "-Wall", "-Werror", "-I", SRC, src, "-o", cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def run_steps(self, steps):
        text = "".join(f"{t} {mv} {ch} {nb}\n" for t, mv, ch, nb in steps)
        out = subprocess.run([self.exe], input=text, capture_output=True, text=True, check=True).stdout
        return out.split()

    def series(self, mvs, start=1, step=1, ch=0, nb=0):
        return [(start + i * step, mv, ch, nb) for i, mv in enumerate(mvs)]

    def test_healthy_battery_is_ok(self):
        self.assertEqual(set(self.run_steps(self.series([3800] * 200))), {"ok"})

    def test_warns_only_after_a_full_minute_below(self):
        out = self.run_steps(self.series([3340] * 61))
        self.assertEqual(out[59], "ok")    # 59 s below
        self.assertEqual(out[60], "warn")  # 60 s below

    def test_short_sag_does_nothing(self):
        steps = self.series([3290] * 50) + self.series([3500] * 10, start=51)
        steps += self.series([3290] * 50, start=61)
        self.assertEqual(set(self.run_steps(steps)), {"ok"})

    def test_turns_off_after_a_minute_below_off_line(self):
        out = self.run_steps(self.series([3290] * 61))
        self.assertEqual(out[59], "ok")
        self.assertEqual(out[60], "off")

    def test_warning_holds_until_clearly_back_up(self):
        steps = self.series([3340] * 61)                       # warned
        steps += self.series([3370] * 30, start=62)            # above the line, inside hysteresis
        steps += self.series([3400] * 2, start=92)             # clearly back up
        out = self.run_steps(steps)
        self.assertEqual(out[60], "warn")
        self.assertEqual(out[61:91], ["warn"] * 30)
        self.assertEqual(out[-1], "ok")

    def test_charging_or_no_battery_never_acts(self):
        self.assertEqual(set(self.run_steps(self.series([3000] * 120, ch=1))), {"ok"})
        self.assertEqual(set(self.run_steps(self.series([3000] * 120, nb=1))), {"ok"})

    def test_charging_resets_the_minute(self):
        steps = self.series([3290] * 50) + [(51, 3290, 1, 0)] + self.series([3290] * 50, start=52)
        self.assertEqual(set(self.run_steps(steps)), {"ok"})

    def test_no_reading_yet_is_ok(self):
        self.assertEqual(set(self.run_steps(self.series([0] * 120))), {"ok"})

    def test_boot10_discharge(self):
        # The first synced logs (boot 10): smoothed voltage once a minute from
        # 3.36 V down to the brownout. Warning about 40 min before turning
        # off, and off at least an hour before the 2.9 V brownout.
        mvs = [3360 - i * 1.25 for i in range(140)]  # about 3.36 V -> 3.19 V over 140 min
        out = self.run_steps([(i * 60 + 1, mv, 0, 0) for i, mv in enumerate(mvs)])
        warn_at = out.index("warn")
        off_at = out.index("off")
        self.assertGreater(off_at - warn_at, 30)
        self.assertLess(mvs[off_at], 3300)


if __name__ == "__main__":
    unittest.main()
