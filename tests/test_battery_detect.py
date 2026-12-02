"""Tests for firmware/src/app/battery_detect.h (the home screen battery icon).

Replays a real run, recorded on the device with the Battery Logger app
(issue #18), through the detector: about 3.4 hours charging on USB, then a
full discharge with Wi-Fi on until the device shut off. The log has one row
a minute (average, lowest and highest reading); the test turns each row back
into 6000 readings, one every 10 ms like the firmware, with noise as wide as
the logged spread.

Compiles a tiny host program with the system C++ compiler, so it runs without
a device. Skipped if no compiler is installed.
"""
import csv
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")
LOG = os.path.join(ROOT, "tests", "data", "battery_run_2026-11-29.csv")

# The run: USB unplugged between minutes 205 and 206; the last row before the
# device shut off is minute 1082.
UNPLUG = 205.5
END = 1082.5

PROGRAM = r"""
#include <stdio.h>
#include "battery_detect.h"
int main() {
    battery::Detector d;
    unsigned seed = 1;
    unsigned now = 0;
    int minute, avg, lo, hi, bad, wifi;
    while (scanf("%d,%d,%d,%d,%d,%d", &minute, &avg, &lo, &hi, &bad, &wifi) == 6) {
        int half = (hi - lo) / 2;
        for (int i = 0; i < 6000; i++) {
            // Triangular noise, mean 0, as wide as the logged spread.
            seed = seed * 1103515245u + 12345u;
            int a = (seed >> 16) % (half + 1);
            seed = seed * 1103515245u + 12345u;
            int b = (seed >> 16) % (half + 1);
            d.read(now, avg + a - b);
            now += 10;
        }
        printf("%d %d %d %d %d %d %d\n", minute, d.percent(), (int)d.phase, d.charging ? 1 : 0,
               (int)d.mv, d.drainLevel, (int)(d.drainPctH * 10));
    }
}
"""

HIGH, MID, LOW = 1, 2, 3


def build(tmp):
    src = os.path.join(tmp, "t.cpp")
    exe = os.path.join(tmp, "t")
    with open(src, "w") as f:
        f.write(PROGRAM)
    subprocess.run([CXX, "-std=c++11", "-O2", "-I",
                    os.path.join(ROOT, "firmware", "src", "app"), src, "-o", exe], check=True)
    return exe


def replay(exe, rows):
    """rows: (minute, avg, lo, hi) tuples. Returns {minute: Row}."""
    data = "".join("%d,%d,%d,%d,0,1\n" % r for r in rows)
    out = subprocess.run([exe], input=data, check=True, capture_output=True, text=True).stdout
    result = {}
    for line in out.splitlines():
        m, pct, phase, charging, mv, level, rate10 = map(int, line.split())
        result[m] = (pct, phase, charging, mv, level, rate10 / 10)
    return result


@unittest.skipUnless(CXX, "no C++ compiler")
class RecordedRun(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.exe = build(cls.tmp.name)
        with open(LOG) as f:
            rows = [r for r in list(csv.reader(f))[1:] if r]
        cls.rows = replay(cls.exe, [tuple(map(int, r[:4])) for r in rows])

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def discharge(self, start=215):
        return [(m, self.rows[m]) for m in sorted(self.rows) if m >= start]

    def test_percent_matches_charge_left(self):
        # On a steady load, the share of the run still to go is the charge left.
        worst = 0
        for m, (pct, *_) in self.discharge():
            truth = 100 * (END - m) / (END - UNPLUG)
            worst = max(worst, abs(pct - truth))
        self.assertLessEqual(worst, 4, "percent strays from the measured charge left")

    def test_percent_never_goes_up_on_battery(self):
        last = 101
        for m, (pct, *_) in self.discharge():
            self.assertLessEqual(pct, last, "percent rose at minute %d" % m)
            last = pct

    def test_full_after_unplug_and_empty_at_shutoff(self):
        self.assertGreaterEqual(self.rows[215][0], 95)
        self.assertLessEqual(self.rows[1082][0], 1)

    def test_phases_go_high_mid_low_once(self):
        seq = []
        for _, (_, phase, *_) in self.discharge():
            if not seq or seq[-1] != phase:
                seq.append(phase)
        self.assertEqual(seq, [HIGH, MID, LOW])

    def test_low_leaves_about_two_hours(self):
        first_low = next(m for m, (_, phase, *_) in self.discharge() if phase == LOW)
        hours_left = (END - first_low) / 60
        self.assertGreater(hours_left, 1.5)
        self.assertLess(hours_left, 2.5)

    def test_charging_seen_then_unplug_seen(self):
        self.assertEqual(self.rows[200][2], 1, "charging not detected before unplug")
        unplug_seen = next(m for m, (_, _, charging, *_) in self.discharge(206) if not charging)
        self.assertLessEqual(unplug_seen, 220, "unplug detected too late")
        for m, (_, _, charging, *_) in self.discharge(unplug_seen):
            self.assertEqual(charging, 0, "charging guessed at minute %d on battery" % m)

    def test_drain_not_known_while_charging_or_just_unplugged(self):
        for m in range(1, 212):  # charging, then the 5 minutes after unplug
            self.assertEqual(self.rows[m][4], 0, "drain shown at minute %d" % m)

    def test_drain_known_after_half_an_hour(self):
        known = [m for m, r in self.discharge(206) if r[4]]
        self.assertTrue(known, "drain never known")
        self.assertLessEqual(known[0], 206 + 5 + 32)

    def test_drain_matches_the_run(self):
        # The run drained 100% in 877 minutes: 6.8 %/h, the medium level.
        rates = [r[5] for m, r in self.discharge(250) if m <= 1070]
        self.assertTrue(all(r >= 0 for r in rates), "drain unknown mid-run")
        rates.sort()
        n = len(rates)
        self.assertGreater(rates[n // 20], 5.0)
        self.assertLess(rates[-n // 20], 9.5)
        levels = [r[4] for m, r in self.discharge(250) if m <= 1070]
        self.assertGreaterEqual(levels.count(2) / len(levels), 0.95)

    def test_steady_run_never_restarts_the_fit(self):
        seen = False
        for m, r in self.discharge(212):
            if m > 1072:
                break  # the last minutes fall too fast for a straight line
            if r[4]:
                seen = True
            elif seen:
                self.fail("drain went back to unknown at minute %d" % m)


@unittest.skipUnless(CXX, "no C++ compiler")
class LoadStep(unittest.TestCase):
    """A made-up run: 1 mV a minute down the upper slope (about 7 %/h), then
    at minute 120 a heavier load makes the voltage sag 40 mV at once."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        exe = build(cls.tmp.name)
        rows = []
        for m in range(1, 241):
            v = 3950 - m - (40 if m >= 120 else 0)
            rows.append((m, v, v - 15, v + 15))
        cls.rows = replay(exe, rows)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_step_restarts_the_fit(self):
        self.assertTrue(self.rows[118][4], "drain not known before the step")
        self.assertTrue(any(self.rows[m][4] == 0 for m in range(120, 124)),
                        "the step was not seen")

    def test_no_burst_of_high_drain(self):
        for m in range(100, 241):
            self.assertNotEqual(self.rows[m][4], 3, "high drain shown at minute %d" % m)

    def test_known_again_half_an_hour_later(self):
        self.assertTrue(self.rows[155][4])
        self.assertEqual(self.rows[240][4], 2)


FLAT_PROGRAM = r"""
#include <math.h>
#include <stdio.h>
#include "battery_detect.h"
int main() {
    battery::Detector d;
    unsigned now = 0;
    for (int m = 0; m < 60; m++) {
        for (int i = 0; i < 6000; i++, now += 10) d.read(now, 4155);
        printf("%d %d %.2f\n", m, signbit(d.drainPctH) ? 1 : 0, d.drainPctH);
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class FullOnUsb(unittest.TestCase):
    """A full battery held up by USB reads flat (boot 18 on 2026-12-02). The
    fit's slope is then 0, and its negation must not be logged as -0.00."""

    def test_flat_drain_is_plus_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            src, exe = os.path.join(tmp, "t.cpp"), os.path.join(tmp, "t")
            with open(src, "w") as f:
                f.write(FLAT_PROGRAM)
            subprocess.run([CXX, "-std=c++11", "-O2", "-I",
                            os.path.join(ROOT, "firmware", "src", "app"), src, "-o", exe], check=True)
            out = subprocess.run([exe], check=True, capture_output=True, text=True).stdout
        known = [line.split() for line in out.splitlines() if not line.endswith("-1.00")]
        self.assertTrue(known, "drain never known")
        for m, negative, text in known:
            self.assertEqual((negative, text), ("0", "0.00"), "minute %s" % m)


if __name__ == "__main__":
    unittest.main()
