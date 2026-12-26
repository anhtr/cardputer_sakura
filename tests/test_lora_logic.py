"""Tests for firmware/src/app/lora_logic.h (the LoRa radio's settings, time on
air and what it may transmit, ADR 0036 and 0038).

Compiles a tiny host program that answers one query per input line, so it runs
without a device. Skipped if no C++ compiler is installed.
"""
import math
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Input lines and what each prints:
#   valid <key> <value>          1 or 0
#   set <key> <value>            changes the settings the next lines use
#   reset                        the default settings again
#   air <bytes>                  ms, 3 decimals
#   settle                       the longest wait for a reading, in us
#   ldro                         1 or 0: low data rate optimization on
#   tx                           why it may not transmit, or "ok"
#   cal <mhz> <mhz>              1 or 0: one image calibration covers both
#   desc                         the log text and its length
#   pkt <b0> <b1> <b2>           rssi snr signal
#   mode <status>                the chip's mode
PROGRAM = r"""
#include <stdio.h>
#include <string.h>
#include "lora_logic.h"
using namespace lora_logic;
Key key(const char *n) {
    for (int k = 0; k < kKeys; k++) if (!strcmp(n, kKeyNames[k])) return (Key)k;
    return kKeys;
}
int main() {
    char cmd[16], name[16];
    Settings s;
    double v;
    while (scanf("%15s", cmd) == 1) {
        if (!strcmp(cmd, "valid")) {
            scanf("%15s %lf", name, &v); printf("%d\n", valid(key(name), v));
        } else if (!strcmp(cmd, "set")) {
            scanf("%15s %lf", name, &v); put(s, key(name), v);
        } else if (!strcmp(cmd, "reset")) {
            s = Settings();
        } else if (!strcmp(cmd, "air")) {
            int n; scanf("%d", &n); printf("%.3f\n", airMs(s, n));
        } else if (!strcmp(cmd, "settle")) {
            printf("%u\n", (unsigned)settleMaxUs(s.bw));
        } else if (!strcmp(cmd, "ldro")) {
            printf("%d\n", ldroOn(s));
        } else if (!strcmp(cmd, "tx")) {
            const char *p = txProblem(s); printf("%s\n", p ? p : "ok");
        } else if (!strcmp(cmd, "cal")) {
            float a, b; scanf("%f %f", &a, &b); printf("%d\n", sameCalibration(a, b));
        } else if (!strcmp(cmd, "desc")) {
            char out[40]; describe(out, sizeof(out), s); printf("%s|%d\n", out, (int)strlen(out));
        } else if (!strcmp(cmd, "pkt")) {
            int a, b, c; scanf("%d %d %d", &a, &b, &c);
            uint8_t raw[3] = {(uint8_t)a, (uint8_t)b, (uint8_t)c};
            float r, n, g; packetStatus(raw, r, n, g); printf("%.1f %.2f %.1f\n", r, n, g);
        } else if (!strcmp(cmd, "mode")) {
            int m; scanf("%i", &m); printf("%s\n", chipMode((uint8_t)m));
        }
    }
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class LoraLogic(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        src = os.path.join(cls.dir, "t.cpp")
        cls.exe = os.path.join(cls.dir, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=gnu++17", "-I", os.path.join(ROOT, "firmware/src/app"), src, "-o", cls.exe],
                       check=True, stderr=subprocess.DEVNULL)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def ask(self, *lines):
        r = subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
        return r.stdout.split("\n")[:-1]

    def settings(self, **kv):
        return ["reset"] + [f"set {k} {v}" for k, v in kv.items()]

    def test_valid_values(self):
        good = ["freq 915", "freq 906.875", "bw 7.8", "bw 31.25", "bw 500", "sf 5", "sf 12", "cr 5", "cr 8",
                "sync 0", "sync 255", "preamble 6", "crc 1", "ldro 2", "power -9", "power 22", "ocp 140"]
        bad = ["freq 149", "freq 961", "freq nan", "bw 100", "bw 0", "sf 4", "sf 13", "sf 7.5", "cr 4", "cr 9",
               "sync 256", "sync -1", "preamble 5", "crc 2", "ldro 3", "power -10", "power 23", "ocp 141", "nope 1"]
        self.assertEqual(self.ask(*("valid " + g for g in good)), ["1"] * len(good))
        self.assertEqual(self.ask(*("valid " + b for b in bad)), ["0"] * len(bad))

    def test_time_on_air(self):
        # Worked by hand from the datasheet's formula (section 6.1.4).
        # SF7 BW125 CR4/5, 8 symbols, CRC, 10 bytes: ceil(96/28)=4 groups of 5,
        # (8 + 4.25 + 8 + 20) * 1.024 ms.
        self.assertEqual(self.ask(*self.settings(sf=7), "air 10"), ["41.216"])
        # SF12: 32.768 ms a symbol, so ldro is on: ceil(76/40)=2 groups.
        self.assertEqual(self.ask(*self.settings(sf=12), "ldro", "air 10"), ["1", "991.232"])
        # SF5 at 500 kHz: 6.25 instead of 4.25 symbols; ceil(96/20)=5 groups.
        self.assertEqual(self.ask(*self.settings(sf=5, bw=500), "air 10"), ["%.3f" % ((8 + 6.25 + 8 + 25) * 0.064)])
        # No CRC takes 16 bits off; one byte at SF12 has nothing left to code.
        self.assertEqual(self.ask(*self.settings(sf=12, crc=0), "air 1"), ["%.3f" % (20.25 * 32.768)])

    def test_scan_waits_longer_at_narrow_bandwidths(self):
        q = []
        for bw in (7.8, 62.5, 125, 500):
            q += self.settings(bw=bw) + ["settle"]
        self.assertEqual(self.ask(*q), ["20000", "16000", "8000", "3000"])

    def test_low_data_rate(self):
        q = []
        for sf, bw, mode in ((10, 125, 2), (11, 125, 2), (11, 250, 2), (12, 250, 2), (12, 125, 0), (7, 125, 1)):
            q += self.settings(sf=sf, bw=bw, ldro=mode) + ["ldro"]
        self.assertEqual(self.ask(*q), ["0", "1", "0", "1", "0", "1"])

    def test_transmits_only_inside_the_us_band(self):
        q = []
        for freq, bw in ((915, 125), (902.3, 125), (902.25, 125), (902.24, 125), (927.75, 125), (927.76, 125),
                         (903, 500), (902.9, 500), (927, 500), (927.1, 500), (902, 7.8), (868, 125), (433, 125)):
            q += self.settings(freq=freq, bw=bw) + ["tx"]
        no = "outside 902-928 MHz"
        self.assertEqual(self.ask(*q), ["ok", "ok", "ok", no, "ok", no, "ok", no, "ok", no, no, no, no])

    def test_bandwidth_is_the_one_the_chip_gets(self):
        # 124.96 is taken as 125, so the band edge is 125 kHz's too.
        q = self.settings(freq=902.24994, bw=124.96) + ["tx", "desc"]
        self.assertEqual(self.ask(*q), ["outside 902-928 MHz", "902.250 sf9 bw125 4/5 -7dBm|27"])
        q = self.settings(bw=499.96, power=22) + ["tx"]
        self.assertEqual(self.ask(*q), ["ok"])

    def test_power_limit_below_500_khz(self):
        q = []
        for bw, power in ((125, -7), (125, -6), (250, 22), (7.8, -6), (7.8, -9), (500, -6), (500, 22)):
            q += self.settings(bw=bw, power=power) + ["tx"]
        loud = "too much power"
        self.assertEqual(self.ask(*q), ["ok", loud, loud, loud, "ok", "ok", "ok"])
        # 50 mV/m at 3 m is E^2 d^2 / 30 watts radiated; less 3 dBi of antenna
        # and 2 dB of the chip's tolerance (ADR 0038).
        at_chip = 10 * math.log10((0.05 * 3) ** 2 / 30 * 1000) - 3
        self.assertLessEqual(-7 + 2, at_chip)

    def test_image_calibration_per_band(self):
        self.assertEqual(self.ask("cal 902 928", "cal 901.8 928.2", "cal 915 868", "cal 863 870", "cal 890 900",
                                  "cal 890 902", "cal 600 625"), ["1", "1", "0", "1", "1", "0", "0"])

    def test_defaults_are_quiet(self):
        # What start() sets: inside the band, quiet enough for 47 CFR 15.249.
        self.assertEqual(self.ask("reset", "tx", "desc"), ["ok", "915.000 sf9 bw125 4/5 -7dBm|27"])

    def test_log_text_fits(self):
        out = self.ask(*self.settings(freq=906.875, sf=12, bw=31.25, cr=8, power=22), "desc")[0]
        self.assertEqual(out, "906.875 sf12 bw31.25 4/8 22dBm|30")

    def test_packet_status_and_mode(self):
        self.assertEqual(self.ask("pkt 200 236 190", "pkt 60 38 60"), ["-100.0 -5.00 -95.0", "-30.0 9.50 -30.0"])
        self.assertEqual(self.ask("mode 0x22", "mode 0x32", "mode 0x52", "mode 0x62", "mode 0"),
                         ["stdby_rc", "stdby_xosc", "rx", "tx", "?"])


if __name__ == "__main__":
    unittest.main()
