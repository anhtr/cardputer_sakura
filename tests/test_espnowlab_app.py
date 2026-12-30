"""ESP-NOW Lab (apps/espnowlab) run for real against the real program of the yellow display
(companions/yellow_display/src/node.h) on a made-up air: the two ends find each other, count
right, and get over losses (ADR 0052).

The checks are in tests/data/espnowlab_app.lua, the air in tests/data/espnow_air.cpp. Skipped
without a C and a C++ compiler.
"""
import glob
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CC = shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")


@unittest.skipIf(CC is None or CXX is None, "no C and C++ compiler")
class EspNowLabTest(unittest.TestCase):
    def test_checks(self):
        src = os.path.join(ROOT, "firmware", "lib", "lua", "src")
        with tempfile.TemporaryDirectory() as tmp:
            exe = os.path.join(tmp, "espnow_air")
            subprocess.run([CC, "-O2", "-w", "-I", src, "-c", *sorted(os.path.abspath(f) for f in glob.glob(os.path.join(src, "l*.c")))],
                           check=True, cwd=tmp)
            subprocess.run([CXX, "-std=c++17", "-O1", "-Wall", "-Wextra", "-Werror", "-I", src, "-o", exe,
                            os.path.join(ROOT, "tests", "data", "espnow_air.cpp"), *glob.glob(os.path.join(tmp, "*.o")), "-lm"],
                           check=True, stderr=subprocess.PIPE, text=True)
            out = subprocess.run([exe, os.path.join(ROOT, "tests", "data", "espnowlab_app.lua"),
                                  os.path.join(ROOT, "apps", "espnowlab")], capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr)
        results = [line.split("|", 1) for line in out.stdout.splitlines()]
        self.assertGreater(len(results), 15)
        for name, result in results:
            with self.subTest(name):
                self.assertEqual(result, "ok")


if __name__ == "__main__":
    unittest.main()
