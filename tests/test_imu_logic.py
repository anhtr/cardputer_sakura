"""Tests for firmware/src/app/imu_logic.h (the motion sensor's settings as
register bits, ADR 0035).

Compiles a tiny host program that answers one query per input line, so it runs
without a device. Skipped if no C++ compiler is installed.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Input lines and what each prints:
#   aodr <hz> / godr <hz>        the register code, or -1
#   arange <g> / grange <dps>    the register code, or -1
#   aconf <odr> <bwp> <perf>     ACC_CONF as hex
#   gconf <odr> <bwp> <perf> <noise>  GYR_CONF as hex
#   aspec <odr> <bwp> <perf> / gspec <odr> <bwp>   1 or 0
#   scale <accRangeReg> <gyrRangeReg>   mg and mdps per LSB
#   temp <raw>                   C, or "none"
#   desc <ctrl> <conf> <ac> <ar> <gc> <gr> <steps> <motion>   the log text (hex registers)
#   tilt <ax> <ay> <az>          pitch and roll, whole degrees
PROGRAM = r"""
#include <stdio.h>
#include <string.h>
#include "imu_logic.h"
using namespace imu_logic;
int main() {
    char cmd[16];
    while (scanf("%15s", cmd) == 1) {
        if (!strcmp(cmd, "aodr") || !strcmp(cmd, "godr")) {
            float hz; scanf("%f", &hz);
            bool a = cmd[0] == 'a';
            printf("%d\n", odrCode(hz, a ? kAccOdrMin : kGyrOdrMin, a ? kAccOdrMax : kGyrOdrMax));
        } else if (!strcmp(cmd, "arange")) {
            int v; scanf("%d", &v); printf("%d\n", accRangeCode(v));
        } else if (!strcmp(cmd, "grange")) {
            int v; scanf("%d", &v); printf("%d\n", gyrRangeCode(v));
        } else if (!strcmp(cmd, "aconf")) {
            int o, b, p; scanf("%d %d %d", &o, &b, &p); printf("%02x\n", accConf(o, b, p));
        } else if (!strcmp(cmd, "gconf")) {
            int o, b, p, n; scanf("%d %d %d %d", &o, &b, &p, &n); printf("%02x\n", gyrConf(o, b, p, n));
        } else if (!strcmp(cmd, "aspec")) {
            int o, b, p; scanf("%d %d %d", &o, &b, &p); printf("%d\n", accInSpec(o, b, p));
        } else if (!strcmp(cmd, "gspec")) {
            int o, b; scanf("%d %d", &o, &b); printf("%d\n", gyrInSpec(o, b));
        } else if (!strcmp(cmd, "scale")) {
            unsigned a, g; scanf("%u %u", &a, &g);
            printf("%.4f %.4f\n", accScale(a) * 1000, gyrScale(g) * 1000);
        } else if (!strcmp(cmd, "temp")) {
            int r; scanf("%d", &r);
            if (tempValid((int16_t)r)) printf("%.2f\n", tempC((int16_t)r)); else printf("none\n");
        } else if (!strcmp(cmd, "desc")) {
            unsigned c, f, ac, ar, gc, gr; int s, m;
            scanf("%x %x %x %x %x %x %d %d", &c, &f, &ac, &ar, &gc, &gr, &s, &m);
            char out[40];
            describe(out, sizeof(out), c, f, ac, ar, gc, gr, s, m);
            printf("%s|%d\n", out, (int)strlen(out));
        } else if (!strcmp(cmd, "tilt")) {
            float x, y, z, p, r; scanf("%f %f %f", &x, &y, &z);
            tilt(x, y, z, p, r);
            printf("%.0f %.0f\n", p + 0.0f, r + 0.0f);
        }
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class ImuLogicTest(unittest.TestCase):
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

    def ask(self, *lines):
        out = subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True,
                             text=True, check=True).stdout.splitlines()
        return out[0] if len(lines) == 1 else out

    def test_odr_codes(self):
        self.assertEqual(self.ask("aodr 0.78", "aodr 3.1", "aodr 12.5", "aodr 100", "aodr 1600"),
                         ["1", "3", "5", "8", "12"])
        self.assertEqual(self.ask("aodr 3200", "aodr 99", "aodr 0"), ["-1", "-1", "-1"])
        self.assertEqual(self.ask("godr 25", "godr 200", "godr 3200", "godr 12.5"), ["6", "9", "13", "-1"])

    def test_ranges(self):
        self.assertEqual(self.ask("arange 2", "arange 16", "arange 3"), ["0", "3", "-1"])
        self.assertEqual(self.ask("grange 2000", "grange 125", "grange 4000"), ["0", "4", "-1"])

    def test_defaults_match_the_register_layout(self):
        # M5Unified's boot state: 100 Hz normal perf; 200 Hz normal perf.
        self.assertEqual(self.ask("aconf 8 2 1"), "a8")
        self.assertEqual(self.ask("gconf 9 2 1 0"), "a9")
        self.assertEqual(self.ask("aconf 7 3 0", "gconf 13 0 0 1"), ["37", "4d"])

    def test_datasheet_limits(self):
        self.assertEqual(self.ask("aspec 8 2 1", "aspec 4 2 1", "aspec 8 4 1", "aspec 12 2 1"),
                         ["1", "0", "0", "1"])
        self.assertEqual(self.ask("aspec 1 7 0", "aspec 10 7 0", "aspec 11 0 0"), ["1", "1", "0"])
        self.assertEqual(self.ask("gspec 6 2", "gspec 13 0", "gspec 9 3", "gspec 5 0"), ["1", "1", "0", "0"])

    def test_scale(self):
        self.assertEqual(self.ask("scale 2 0"), "0.2441 61.0352")  # 8 g, 2000 dps
        self.assertEqual(self.ask("scale 0 4"), "0.0610 3.8147")   # 2 g, 125 dps

    def test_temperature(self):
        self.assertEqual(self.ask("temp 0", "temp 512", "temp -1024", "temp -32768"),
                         ["23.00", "24.00", "21.00", "none"])

    def test_log_text(self):
        self.assertEqual(self.ask("desc 0e 00 a8 02 a9 00 0 0"), "a100Hz/8g g200Hz/2000|21")
        self.assertEqual(self.ask("desc 08 01 a8 02 a9 00 1 1"), "a-off g-off ps steps move|25")
        self.assertEqual(self.ask("desc 0e 00 01 00 a9 04 0 0"), "a0.78Hz/2g g200Hz/125|21")
        self.assertEqual(self.ask("desc 0e 00 05 00 a9 04 0 0"), "a12.5Hz/2g g200Hz/125|21")

    def test_log_text_fits_the_event_log(self):
        out = self.ask("desc 0e 01 0c 03 ad 00 1 1")
        text, n = out.split("|")
        self.assertEqual(text, "a1600Hz/16g g3200Hz/2000 ps steps move")
        self.assertLessEqual(int(n), 39)

    def test_tilt(self):
        self.assertEqual(self.ask("tilt 0 0 1", "tilt -1 0 0", "tilt 0 1 0", "tilt 0 0.5 0.5"),
                         ["0 0", "90 0", "0 90", "0 45"])


if __name__ == "__main__":
    unittest.main()
