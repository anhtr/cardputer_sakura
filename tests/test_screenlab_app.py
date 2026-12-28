"""Screen Lab (apps/screenlab) run for real, with stand-in hardware: its keys, its limits, and
that nothing in it flashes more than 3 times a second (ADR 0043).

The checks are in tests/data/screenlab_app.lua. Compiles Lua with the system C compiler;
skipped if there is none.
"""
import glob
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CC = shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")


@unittest.skipIf(CC is None, "no C compiler")
class ScreenLabTest(unittest.TestCase):
    def test_checks(self):
        src = os.path.join(ROOT, "firmware", "lib", "lua", "src")
        with tempfile.TemporaryDirectory() as tmp:
            exe = os.path.join(tmp, "lua_run")
            subprocess.run([CC, "-O2", "-w", "-I", src, "-o", exe, os.path.join(ROOT, "tools", "lua_run.c"),
                            *sorted(glob.glob(os.path.join(src, "l*.c"))), "-lm"], check=True, stderr=subprocess.DEVNULL)
            out = subprocess.run([exe, os.path.join(ROOT, "tests", "data", "screenlab_app.lua"),
                                  os.path.join(ROOT, "apps", "screenlab")], capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr)
        results = [line.split("|", 1) for line in out.stdout.splitlines()]
        self.assertGreater(len(results), 10)
        for name, result in results:
            with self.subTest(name):
                self.assertEqual(result, "ok")


if __name__ == "__main__":
    unittest.main()
