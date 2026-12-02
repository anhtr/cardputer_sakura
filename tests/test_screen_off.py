"""Tests for firmware/src/app/screen_off_logic.h (screen-off mode, issue #5).

Drives the logic through scripted loops (one line per loop) with a tiny host
program compiled by the system C++ compiler, so it runs without a device.
Skipped if no compiler is installed.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Input lines: "enter <now> <keys>", "leave <now>", "message <now>" (leave
# with no embargo), or
# "tick <now> <keys> <allowedOnly> <g0Pressed> <g0Settled>".
# Each tick prints "<wake> <keysForApp> <g0Free> <isOff>".
# "code <name>" prints the key code or -1.
PROGRAM = r"""
#include <stdio.h>
#include <string.h>
#include "screen_off_logic.h"
int main() {
    screen_off::Logic l;
    char cmd[32], name[32];
    while (scanf("%31s", cmd) == 1) {
        if (!strcmp(cmd, "enter")) {
            unsigned now; int keys;
            scanf("%u %d", &now, &keys);
            l.enter(now, keys);
        } else if (!strcmp(cmd, "leave")) {
            unsigned now;
            scanf("%u", &now);
            l.leave(now);
        } else if (!strcmp(cmd, "message")) {
            unsigned now;
            scanf("%u", &now);
            l.leave(now, false);
        } else if (!strcmp(cmd, "code")) {
            scanf("%31s", name);
            uint8_t c;
            printf("%d\n", screen_off::keyCodeFor(name, c) ? c : -1);
        } else {
            unsigned now; int keys, a, p, s;
            scanf("%u %d %d %d %d", &now, &keys, &a, &p, &s);
            screen_off::Input in{now, keys, a != 0, p != 0, s != 0};
            auto o = l.tick(in);
            printf("%d %d %d %d\n", o.wake, o.keysForApp, o.g0Free, l.isOff());
        }
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class ScreenOffTest(unittest.TestCase):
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
                             text=True, check=True).stdout.split("\n")
        return [tuple(int(x) for x in line.split()) for line in out if line]

    # (wake, keysForApp, g0Free, isOff)
    ON = (0, 1, 1, 0)

    def test_on_passes_everything(self):
        self.assertEqual(self.run_script(["tick 0 1 0 0 1", "tick 10 0 0 1 1"]), [self.ON, self.ON])

    def test_keys_hidden_while_off(self):
        r = self.run_script(["enter 0 0", "tick 100 1 0 0 1"])
        self.assertEqual(r, [(0, 0, 0, 1)])

    def test_embargo_ignores_early_presses(self):
        r = self.run_script([
            "enter 0 0",
            "tick 500 1 0 0 1",   # key in the first second: nothing
            "tick 600 1 0 1 0",   # G0 in the first second (key still held): nothing
            "tick 1200 1 0 0 1",  # key still held from before: not a new press
        ])
        self.assertTrue(all(x[0] == 0 and x[3] == 1 for x in r))

    def test_key_wakes_after_embargo_and_is_swallowed(self):
        r = self.run_script([
            "enter 0 0",
            "tick 1000 1 0 0 1",  # new press: wake
            "tick 1010 1 0 0 1",  # still held: hidden
            "tick 1020 0 0 0 1",  # released
            "tick 1030 1 0 0 1",  # impatient press within 1 s of waking: swallowed
            "tick 2030 1 0 0 1",  # still held after the wait: still hidden
            "tick 2040 0 0 0 1",  # released
            "tick 2050 1 0 0 1",  # next press reaches the app
        ])
        self.assertEqual(r, [(1, 0, 0, 0), (0, 0, 0, 0), (0, 1, 0, 0), (0, 0, 0, 0),
                             (0, 0, 1, 0), self.ON, self.ON])

    def test_g0_wakes_and_its_click_is_absorbed(self):
        r = self.run_script([
            "enter 0 0",
            "tick 2000 0 0 1 0",  # G0 down: wake
            "tick 2100 0 0 0 0",  # released, click not decided yet: G0 bindings held
            "tick 2700 0 0 0 1",  # settled, but within 1 s of waking
            "tick 3000 0 0 0 1",  # past the wait
        ])
        self.assertEqual(r, [(1, 0, 0, 0), (0, 1, 0, 0), (0, 1, 0, 0), self.ON])

    def test_g0_click_after_waking_is_ignored(self):
        r = self.run_script([
            "enter 0 0",
            "tick 1000 1 0 0 1",  # key wakes
            "tick 1100 0 0 0 1",
            "tick 1500 0 0 1 0",  # impatient G0 press
            "tick 2100 0 0 0 0",  # past the wait, its click not decided yet: held
            "tick 2200 0 0 0 1",  # settled
        ])
        self.assertEqual([x[2] for x in r], [0, 0, 0, 0, 1])

    def test_allowed_keys_pass_without_waking(self):
        r = self.run_script([
            "enter 0 0",
            "tick 1500 1 1 0 1",  # allowed key: passes, stays off
            "tick 1600 0 0 0 1",
            "tick 1700 2 0 0 1",  # allowed + another key: wakes
        ])
        self.assertEqual(r, [(0, 1, 0, 1), (0, 1, 0, 1), (1, 0, 0, 0)])

    def test_allowed_key_swapped_for_another_wakes(self):
        r = self.run_script([
            "enter 0 0",
            "tick 1500 1 1 0 1",  # allowed key held
            "tick 1510 1 0 0 1",  # swapped for an unallowed one between loops
        ])
        self.assertEqual(r, [(0, 1, 0, 1), (1, 0, 0, 0)])

    def test_leave_from_code(self):
        r = self.run_script(["enter 0 0", "leave 5", "tick 10 1 0 0 1", "tick 1100 0 0 0 1"])
        self.assertEqual(r, [(0, 0, 0, 0), self.ON])

    def test_leave_for_a_message_takes_the_first_key(self):
        # Woken by the system (low battery), not by a key: no 1 s wait.
        r = self.run_script(["enter 0 0", "message 5", "tick 10 1 0 0 1"])
        self.assertEqual(r[0][:2], (0, 1))

    def test_millis_wrap(self):
        r = self.run_script(["enter 4294967000 0", "tick 100 1 0 0 1"])  # 396 ms later
        self.assertEqual(r[0][0], 0)
        r = self.run_script(["enter 4294967000 0", "tick 800 1 0 0 1"])  # 1096 ms later
        self.assertEqual(r[0][0], 1)

    def test_key_codes(self):
        names = ["a", "A", "up", "down", "left", "right", "space", "enter", "fn", "opt", "bogus", "upx"]
        r = self.run_script(["code " + n for n in names])
        self.assertEqual([x[0] for x in r],
                         [97, 97, ord(";"), ord("."), ord(","), ord("/"), 32, 0x28, 0xFF, 0, -1, -1])


if __name__ == "__main__":
    unittest.main()
