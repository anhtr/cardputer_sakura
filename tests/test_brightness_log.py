"""Tests for firmware/src/app/brightness_log.h (when a `brightness` event is
logged, ADR 0028).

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

# Input lines: "set <now> <from> <to>", "tick <now>", "flush <now>".
# tick and flush print the logged level, or "-" when nothing is logged.
PROGRAM = r"""
#include <stdio.h>
#include <string.h>
#include "brightness_log.h"
int main() {
    screen_off::BrightnessLog b;
    char cmd[16];
    unsigned now;
    while (scanf("%15s %u", cmd, &now) == 2) {
        if (!strcmp(cmd, "set")) {
            unsigned from, to;
            scanf("%u %u", &from, &to);
            b.changed(now, (uint8_t)from, (uint8_t)to);
            continue;
        }
        uint8_t level;
        bool log = !strcmp(cmd, "tick") ? b.due(now, level) : b.flush(level);
        if (log) printf("%u\n", (unsigned)level);
        else printf("-\n");
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class BrightnessLogTest(unittest.TestCase):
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
        out = subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True,
                             text=True, check=True).stdout.split()
        return out

    def test_nothing_without_a_change(self):
        self.assertEqual(self.run_script(["tick 0", "tick 5000", "flush 6000"]), ["-", "-", "-"])

    def test_single_change_logged_after_settling(self):
        r = self.run_script(["set 100 127 255", "tick 500", "tick 1099", "tick 1100", "tick 3000"])
        self.assertEqual(r, ["-", "-", "255", "-"])

    def test_held_slider_gives_one_row(self):
        # 40 steps 50 ms apart (what the LED app's hold-repeat looked like in
        # the device's event log: about two rows a second for two minutes).
        lines, level = [], 255
        for i in range(40):
            lines.append(f"set {i * 50} {level} {level - 5}")
            level -= 5
            lines.append(f"tick {i * 50 + 1}")
        lines += ["tick 2949", "tick 2950", "tick 9000"]
        r = self.run_script(lines)
        self.assertEqual(r[:-3], ["-"] * 40)
        self.assertEqual(r[-3:], ["-", str(level), "-"])

    def test_back_to_the_start_is_not_logged(self):
        r = self.run_script(["set 0 127 200", "set 300 200 127", "tick 2000"])
        self.assertEqual(r, ["-"])

    def test_constant_changes_logged_every_max_hold(self):
        # A change every 100 ms never settles; it is still logged every 10 s.
        lines, level = [], 0
        for i in range(250):  # 25 s
            now = i * 100
            lines.append(f"set {now} {level} {(level + 1) % 256}")
            level = (level + 1) % 256
            lines.append(f"tick {now}")
        r = self.run_script(lines)
        logged_at = [i * 100 for i, x in enumerate(r) if x != "-"]
        self.assertEqual(logged_at, [10000, 20100])  # the next run starts at the next change

    def test_flush_before_screen_off(self):
        r = self.run_script(["set 0 127 64", "flush 200", "tick 5000"])
        self.assertEqual(r, ["64", "-"])

    def test_flush_with_nothing_moved(self):
        r = self.run_script(["set 0 127 64", "set 100 64 127", "flush 200"])
        self.assertEqual(r, ["-"])


if __name__ == "__main__":
    unittest.main()
