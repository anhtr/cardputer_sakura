"""Dino Run marathon scoring: letting the dinosaur run without input must not pay.

Plays the real app (apps/dino/main.lua) in marathon mode without jumping, for
10 minutes per seed, in the host Lua runner that tools/check_apps.sh builds.
The owner's targets for this rule: an idle run nets about zero in the long
run and averages no more than 100 points at 3:00 (a hit costs 0.57 of the
obstacle's bonus plus the distance points since the last obstacle; see the
app's development notes for the simulation that chose it).

Compiles Lua with the system C compiler; skipped if there is none.
Run: python3 -m unittest discover -s tests
"""
import glob
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CC = shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")
SEEDS = range(1, 13)


@unittest.skipIf(CC is None, "no C compiler")
class IdleMarathon(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.exe = os.path.join(cls.tmp.name, "lua_run")
        src = os.path.join(ROOT, "firmware", "lib", "lua", "src")
        lua_c = sorted(glob.glob(os.path.join(src, "l*.c")))
        subprocess.run([CC, "-O2", "-I", src, "-o", cls.exe,
                        os.path.join(ROOT, "tools", "lua_run.c"), *lua_c, "-lm"],
                       check=True)
        cls.runs = []
        for seed in SEEDS:
            out = subprocess.run(
                [cls.exe, os.path.join(ROOT, "tests", "data", "dino_idle.lua"),
                 os.path.join(ROOT, "apps", "dino", "main.lua"), str(seed)],
                check=True, capture_output=True, text=True, cwd=ROOT).stdout.split()
            cls.runs.append((int(out[0]), int(out[1])))

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def mean(self, i):
        return sum(r[i] for r in self.runs) / len(self.runs)

    def test_three_minutes_at_most_100(self):
        self.assertLessEqual(self.mean(0), 100, self.runs)

    def test_long_run_about_zero(self):
        # Seen in simulation: idle averages within about +-300 at any point.
        self.assertLess(abs(self.mean(1)), 400, self.runs)
        self.assertLess(abs(self.mean(1) - self.mean(0)), 400, self.runs)


if __name__ == "__main__":
    unittest.main()
