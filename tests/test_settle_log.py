"""Tests for firmware/src/app/settle_log.h (when a low-level backlight or panel
setting is logged, ADR 0032).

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

# Input lines: "base <text>", "set <now>", "tick <now> <text>", "flush <now> <text>".
# tick and flush print the text logged, or "-" when nothing is logged.
PROGRAM = r"""
#include <stdio.h>
#include <string.h>
#include "settle_log.h"
int main() {
    settle_log::SettleLog s;
    char cmd[16], text[64];
    unsigned now;
    while (scanf("%15s", cmd) == 1) {
        if (!strcmp(cmd, "base")) {
            scanf("%63s", text);
            s.baseline(text);
        } else if (!strcmp(cmd, "set")) {
            scanf("%u", &now);
            s.changed(now);
        } else {
            scanf("%u %63s", &now, text);
            bool log = !strcmp(cmd, "tick") ? s.due(now, text) : s.flush(text);
            printf("%s\n", log ? text : "-");
        }
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class SettleLogTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        src = os.path.join(cls.tmp, "t.cpp")
        cls.exe = os.path.join(cls.tmp, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++17", "-Wall", "-Werror", "-I",
                        os.path.join(ROOT, "firmware", "src", "app"), src, "-o", cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def run_script(self, lines):
        return subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True,
                              text=True, check=True).stdout.split()

    def test_nothing_without_a_change(self):
        self.assertEqual(self.run_script(["base default", "tick 5000 default", "flush 6000 x"]), ["-", "-"])

    def test_change_logged_once_settled(self):
        r = self.run_script(["base default", "set 100", "tick 500 pwm_1000Hz", "tick 1099 pwm_1000Hz",
                             "tick 1100 pwm_1000Hz", "tick 3000 pwm_1000Hz"])
        self.assertEqual(r, ["-", "-", "pwm_1000Hz", "-"])

    def test_held_slider_gives_one_row(self):
        lines = ["base default"]
        for i in range(40):  # a key repeating every 70 ms
            lines += [f"set {i * 70}", f"tick {i * 70 + 1} pwm_{i}"]
        lines += ["tick 3729 pwm_39", "tick 3730 pwm_39"]
        r = self.run_script(lines)
        self.assertEqual(r[:-1], ["-"] * 41)
        self.assertEqual(r[-1], "pwm_39")

    def test_back_where_it_started_is_not_logged(self):
        r = self.run_script(["base rate_15", "set 0", "set 300", "tick 2000 rate_15"])
        self.assertEqual(r, ["-"])

    def test_constant_changes_logged_every_max_hold(self):
        lines = ["base default"]
        for i in range(250):  # a change every 100 ms for 25 s
            lines += [f"set {i * 100}", f"tick {i * 100} v{i}"]
        r = self.run_script(lines)
        logged_at = [i * 100 for i, x in enumerate(r[:250]) if x != "-"]
        self.assertEqual(logged_at, [10000, 20100])

    def test_flush_logs_pending_change_now(self):
        r = self.run_script(["base default", "set 0", "flush 200 high", "tick 5000 high"])
        self.assertEqual(r, ["high", "-"])

    def test_restore_to_default_logged_after_a_logged_change(self):
        # restore(): a change is logged, then "default" once (not again).
        r = self.run_script(["base default", "set 0", "tick 2000 low", "set 3000", "flush 3000 default",
                             "set 4000", "flush 4000 default"])
        self.assertEqual(r, ["low", "default", "-"])

    def test_long_text_is_cut_to_the_event_detail(self):
        long = "x" * 60
        r = self.run_script(["base default", "set 0", f"tick 2000 {long}", "set 3000", f"tick 5000 {long}"])
        self.assertEqual(r, [long, "-"])  # compared on the 39 characters kept


if __name__ == "__main__":
    unittest.main()
