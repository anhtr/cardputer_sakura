"""Tests for firmware/src/runtime/led_log.h (when `led_on` and `led_off` are
logged, ADR 0030).

Drives the class through scripted lines with a tiny host program compiled by
the system C++ compiler, so it runs without a device. Skipped if no compiler
is installed.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Input lines: "lit <now>", "dark <now>", "tick <now>", "flush <now>".
# Each prints "on", "off" or "-" (nothing logged).
PROGRAM = r"""
#include <stdio.h>
#include <string.h>
#include "led_log.h"
int main() {
    api::LedLog l;
    char cmd[16];
    unsigned now;
    while (scanf("%15s %u", cmd, &now) == 2) {
        if (!strcmp(cmd, "lit")) printf(l.changed(now, true) ? "on\n" : "-\n");
        else if (!strcmp(cmd, "dark")) printf(l.changed(now, false) ? "on\n" : "-\n");
        else if (!strcmp(cmd, "tick")) printf(l.due(now) ? "off\n" : "-\n");
        else printf(l.flush() ? "off\n" : "-\n");
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class LedLogTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        src = os.path.join(cls.tmp, "t.cpp")
        cls.exe = os.path.join(cls.tmp, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++17", "-Wall", "-Werror", "-I",
                        os.path.join(ROOT, "firmware", "src", "runtime"), src, "-o", cls.exe],
                       check=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def run_script(self, lines):
        return subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True,
                              text=True, check=True).stdout.split()

    def logged(self, lines):
        return [(line, out) for line, out in zip(lines, self.run_script(lines)) if out != "-"]

    def test_nothing_while_dark(self):
        self.assertEqual(self.logged(["dark 0", "tick 5000", "flush 6000"]), [])

    def test_on_logged_at_once_off_after_settling(self):
        r = self.run_script(["lit 100", "lit 116", "dark 500", "tick 1499", "tick 1500",
                             "tick 3000"])
        self.assertEqual(r, ["on", "-", "-", "-", "off", "-"])

    def test_blink_is_one_on_row(self):
        # The LED app's blink: 500 ms lit, 500 ms dark, led.set every 16 ms
        # frame, for 11.5 s (boot 19 on 2026-12-02 logged 24 rows for this).
        lines = []
        for now in range(0, 11500, 16):
            lines.append(("lit " if (now // 500) % 2 == 0 else "dark ") + str(now))
            lines.append(f"tick {now}")
        lines += ["dark 11500", "tick 12499", "tick 12500"]
        self.assertEqual(self.logged(lines), [("lit 0", "on"), ("tick 12500", "off")])

    def test_breathe_dip_is_not_logged(self):
        # Breathe goes dark for about 170 ms at the bottom of each 3 s cycle.
        lines = ["lit 0"]
        for cycle in range(5):
            start = cycle * 3000 + 2900
            lines += [f"dark {start}", f"tick {start + 169}", f"lit {start + 170}",
                      f"tick {start + 2000}"]
        self.assertEqual(self.logged(lines), [("lit 0", "on")])

    def test_dark_time_counts_from_when_it_went_dark(self):
        # Dark sent every frame must not push the settle time back.
        lines = ["lit 0", "dark 100"] + [f"dark {t}" for t in range(116, 1100, 16)]
        lines += ["tick 1099", "tick 1100"]
        self.assertEqual(self.logged(lines), [("lit 0", "on"), ("tick 1100", "off")])

    def test_on_again_after_a_logged_off(self):
        r = self.run_script(["lit 0", "dark 100", "tick 1100", "lit 2000", "dark 2100",
                             "tick 3100"])
        self.assertEqual(r, ["on", "-", "off", "on", "-", "off"])

    def test_flush_on_exit(self):
        self.assertEqual(self.run_script(["lit 0", "flush 50", "tick 5000"]), ["on", "off", "-"])
        # Dark but not settled yet: still logged once, at exit.
        self.assertEqual(self.run_script(["lit 0", "dark 50", "flush 60", "tick 5000"]),
                         ["on", "-", "off", "-"])
        # Already logged off: nothing more.
        self.assertEqual(self.run_script(["lit 0", "dark 50", "tick 1050", "flush 2000"]),
                         ["on", "-", "off", "-"])

    def test_millis_wraps(self):
        start = 2**32 - 300
        r = self.run_script([f"lit {start}", f"dark {start + 100}", "tick 500", "tick 800"])
        self.assertEqual(r, ["on", "-", "-", "off"])


if __name__ == "__main__":
    unittest.main()
