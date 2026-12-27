"""Tests for firmware/src/app/mic_logic.h (the microphone's settings as
register bits, its readings, and the clips' file format, ADR 0042).

Compiles a tiny host program that answers one query per input line, so it runs
without a device. Skipped if no C++ compiler is installed.
"""
import cmath
import io
import math
import os
import random
import shutil
import subprocess
import tempfile
import unittest
import wave

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Input lines and what each prints:
#   set <key> <value>...  -       the registers after these settings, or "no"
#   desc <key> <value>... -       the event log's text
#   level <n> <samples>           rms, peak, offset, lo, hi, clipped
#   varies <n> <samples>          1, or 0 if they are all the same
#   fft <1024 samples>            the 512 powers
#   tone <rate> <1024 samples>    strongest frequency and its level, or "none"
#   bands <n> <1024 samples>      the bytes
#   aw <hz>                       A-weighting in dB
#   trig <within> <mid> <n> <samples>
#   name <text>                   boot and number, or "no"
#   header <rate> <bytes> <gain> <auto> <peak> <lost>   the header as hex, env[i] = i
#   parse <file size> <hex>       rate bytes gain auto peak lost ms steps, or "no"
#   boost <v> <factor>
PROGRAM = r"""
#include <stdlib.h>
#include "mic_logic.h"
using namespace mic_logic;
static int16_t x[4096];
static float buf[kFft];
static void samples(int n) { for (int i = 0; i < n; i++) { int v; scanf("%d", &v); x[i] = v; } }
int main() {
    char cmd[16];
    while (scanf("%15s", cmd) == 1) {
        if (!strcmp(cmd, "set") || !strcmp(cmd, "desc")) {
            Settings s; bool ok = true; char key[16]; double v;
            while (scanf("%15s", key) == 1 && strcmp(key, "-")) {
                scanf("%lf", &v);
                int k = 0; while (kKeyNames[k] && strcmp(kKeyNames[k], key)) k++;
                ok = apply(s, (Key)k, v) && ok;
            }
            if (!ok) { puts("no"); continue; }
            if (cmd[0] == 'd') { char d[40]; describe(d, sizeof(d), s); puts(d); continue; }
            RegValue r[kSettingRegs]; registers(s, r);
            for (auto &q : r) printf("%02x=%02x ", q.reg, q.value);
            puts("");
        } else if (!strcmp(cmd, "level")) {
            int n; scanf("%d", &n); samples(n);
            Meter m; m.add(x, n / 2); m.add(x + n / 2, n - n / 2);
            printf("%.2f %.2f %.2f %d %d %u\n", m.rmsDb(), m.peakDb(), m.offset(), m.lo, m.hi, m.clipped);
        } else if (!strcmp(cmd, "varies")) {
            int n; scanf("%d", &n); samples(n);
            printf("%d\n", varies(x, n));
        } else if (!strcmp(cmd, "fft")) {
            samples(kFft); powerSpectrum(x, buf);
            for (int i = 0; i < kBins; i++) printf("%.9g ", buf[i]);
            puts("");
        } else if (!strcmp(cmd, "tone")) {
            int rate; scanf("%d", &rate); samples(kFft); powerSpectrum(x, buf);
            float hz, l;
            if (strongest(buf, rate, 60, hz, l)) printf("%.2f %.2f\n", hz, l); else puts("none");
        } else if (!strcmp(cmd, "bands")) {
            int n; scanf("%d", &n); samples(kFft); powerSpectrum(x, buf);
            uint8_t b[kBins]; bands(buf, n, b);
            for (int i = 0; i < n; i++) printf("%d ", b[i]);
            puts("");
        } else if (!strcmp(cmd, "aw")) {
            float hz; scanf("%f", &hz); printf("%.2f\n", 10 * log10f(aWeight(hz)));
        } else if (!strcmp(cmd, "trig")) {
            int w, n; float mid; scanf("%d %f %d", &w, &mid, &n); samples(n); printf("%d\n", trigger(x, w, mid));
        } else if (!strcmp(cmd, "name")) {
            char t[64]; scanf("%63s", t); uint32_t b, n;
            if (parseName(t, b, n)) printf("%u %u\n", b, n); else puts("no");
        } else if (!strcmp(cmd, "header")) {
            Clip c; unsigned r, b, p, l; int g, a;
            scanf("%u %u %d %d %u %u", &r, &b, &g, &a, &p, &l);
            c.rate = r, c.bytes = b, c.gain = g, c.autoGain = a, c.peak = p, c.lost = l;
            for (int i = 0; i < kEnvelope; i++) c.envelope[i] = i;
            uint8_t h[kHeader]; writeHeader(c, h);
            for (uint8_t v : h) printf("%02x", v);
            puts("");
        } else if (!strcmp(cmd, "parse")) {
            unsigned size; static char hex[2 * kHeader + 1]; scanf("%u %1024s", &size, hex);
            uint8_t h[kHeader];
            for (size_t i = 0; i < kHeader; i++) { unsigned v; sscanf(hex + 2 * i, "%2x", &v); h[i] = v; }
            Clip c;
            if (!readHeader(h, size, c)) { puts("no"); continue; }
            printf("%u %u %d %d %u %u %u %d %d\n", c.rate, c.bytes, c.gain, c.autoGain, c.peak, c.lost, c.ms(), c.steps(), c.envelope[200]);
        } else if (!strcmp(cmd, "boost")) {
            int v; float f; scanf("%d %f", &v, &f); printf("%d\n", boosted(v, f));
        }
    }
}
"""


def sine(hz, rate, amp, n=1024, phase=0.3):
    return [round(amp * math.sin(2 * math.pi * hz * i / rate + phase)) for i in range(n)]


def line(*parts):
    return " ".join(" ".join(map(str, p)) if isinstance(p, list) else str(p) for p in parts)


@unittest.skipUnless(CXX, "no C++ compiler")
class MicLogic(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory()
        src = os.path.join(cls.dir.name, "t.cpp")
        cls.exe = os.path.join(cls.dir.name, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++17", "-Wall", "-Wno-unused-result", "-O1", "-I",
                        os.path.join(ROOT, "firmware/src/app"), src, "-o", cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.dir.cleanup()

    def ask(self, *lines):
        out = subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
        got = out.stdout.splitlines()
        self.assertEqual(len(got), len(lines))
        return got

    def regs(self, text):
        return dict(p.split("=") for p in self.ask("set " + text + " -")[0].split())

    def test_defaults(self):
        # 24 dB of amplifier, the chip's own scale, 0 dB, filter on, equalizer bypassed.
        self.assertEqual(self.regs(""), {"0f": "00", "14": "18", "16": "04", "17": "bf", "18": "05", "19": "b7",
                                         "1a": "00", "1b": "0c", "1c": "6a"})

    def test_registers(self):
        self.assertEqual(self.regs("gain 0")["14"], "10")
        self.assertEqual(self.regs("gain 30")["14"], "1a")
        self.assertEqual(self.regs("scale 42")["16"], "07")
        self.assertEqual(self.regs("volume -95.5")["17"], "00")
        self.assertEqual(self.regs("volume 32")["17"], "ff")
        self.assertEqual(self.regs("volume -0.5")["17"], "be")
        self.assertEqual(self.regs("auto 1 auto_step 15")["18"], "8f")
        self.assertEqual(self.regs("gate 6 gate_wait 2 auto_step 0"), {**self.regs("auto_step 0"), "18": "40", "1a": "26"})
        self.assertEqual(self.regs("auto_max 15 auto_min 0")["19"], "f0")
        self.assertEqual(self.regs("low_cut 0 cut1 31 cut2 3")["1c"], "43")
        self.assertEqual(self.regs("cut1 31")["1b"], "1f")
        # The DAC's low-power bits (7 and 2) are the speaker's: never touched.
        self.assertEqual(int(self.regs("low_power 1")["0f"], 16) & 0x84, 0)

    def test_values_the_chip_does_not_have(self):
        for bad in ("gain 1", "gain 33", "gain -3", "scale 3", "scale 48", "volume 0.3", "volume 32.5", "volume -96",
                    "volume nan", "rate 96000", "rate 16001", "cut1 32", "cut2 -1", "auto_max 16", "gate 16",
                    "gate -2", "gate_wait 16", "gain nan"):
            self.assertEqual(self.ask("set %s -" % bad), ["no"], bad)

    def test_description_fits_the_event_log(self):
        self.assertEqual(self.ask("desc -"), ["16000Hz 24/24/+0.0dB"])
        full = self.ask("desc rate 48000 gain 30 scale 42 volume -95.5 low_cut 0 auto 1 gate 3 low_power 1 -")[0]
        self.assertLess(len(full), 40)
        self.assertTrue(full.startswith("48000Hz 30/42/-95.5dB nocut auto"))

    def test_levels(self):
        # A full-scale sine is 0 dBFS, both as level and as peak.
        rms, peak, *_ = map(float, self.ask(line("level", 1600, sine(1000, 16000, 32767, 1600)))[0].split())
        self.assertAlmostEqual(rms, 0, delta=0.05)
        self.assertAlmostEqual(peak, 0, delta=0.05)
        rms, peak, off, lo, hi, clipped = map(float, self.ask(
            line("level", 1600, [v + 500 for v in sine(1000, 16000, 327.68, 1600)]))[0].split())
        self.assertAlmostEqual(rms, -40, delta=0.05)  # a constant offset is no sound
        self.assertAlmostEqual(off, 500, delta=0.5)
        self.assertEqual(clipped, 0)
        self.assertEqual(self.ask("level 4 0 0 0 0"), ["-127.50 -127.50 0.00 0 0 0"])
        self.assertEqual(self.ask("level 4 32767 -32768 32700 100")[0].split()[-1], "3")

    def test_a_stuck_data_line_is_no_sound(self):
        # All ones is what the ADV sent while something held the pin high.
        self.assertEqual(self.ask("varies 6 -1 -1 -1 -1 -1 -1", "varies 6 0 0 0 0 0 0", "varies 6 0 0 0 0 0 1"),
                         ["0", "0", "1"])

    def test_spectrum_matches_a_plain_dft(self):
        rnd = random.Random(5)
        x = [rnd.randint(-9000, 9000) for _ in range(1024)]
        got = [float(v) for v in self.ask(line("fft", x))[0].split()]
        mean = sum(x) / 1024
        w = [(v - mean) / 32768 * (0.5 - 0.5 * math.cos(2 * math.pi * i / 1024)) for i, v in enumerate(x)]
        for k in list(range(0, 12)) + [100, 255, 256, 257, 400, 500, 510, 511]:
            want = abs(sum(v * cmath.exp(-2j * math.pi * i * k / 1024) for i, v in enumerate(w))) ** 2 * (4 / 1024) ** 2
            self.assertAlmostEqual(got[k], want, delta=1e-7 + want * 1e-3, msg=str(k))

    def test_tone(self):
        for rate in (8000, 16000, 48000):
            for hz in (440, 1318.5, 3000):
                got, level = map(float, self.ask(line("tone", rate, sine(hz, rate, 3276.8)))[0].split())
                self.assertAlmostEqual(got, hz, delta=rate / 1024 * 0.1)
                self.assertAlmostEqual(level, -20, delta=1.5)
        self.assertEqual(self.ask(line("tone", 16000, [0] * 1024)), ["none"])
        self.assertEqual(self.ask(line("tone", 16000, [900] * 1024)), ["none"])

    def test_bands(self):
        got = [int(v) for v in self.ask(line("bands", 72, sine(1000, 16000, 3276.8)))[0].split()]
        self.assertEqual(got.index(max(got)), 9)  # 1000 of 8000 Hz
        self.assertAlmostEqual(max(got) * 0.5 - 127.5, -20, delta=1.5)
        self.assertEqual(len(self.ask(line("bands", 512, [0] * 1024))[0].split()), 512)
        self.assertEqual(set(self.ask(line("bands", 86, [0] * 1024))[0].split()), {"0"})

    def test_a_weighting(self):  # IEC 61672-1, table 3
        for hz, want in ((31.5, -39.4), (100, -19.1), (500, -3.2), (1000, 0), (2000, 1.2), (4000, 1.0), (8000, -1.1)):
            self.assertAlmostEqual(float(self.ask("aw %g" % hz)[0]), want, delta=0.15)

    def test_trigger(self):
        self.assertEqual(self.ask("trig 5 0 6 5 3 -2 -1 4 9"), ["4"])
        self.assertEqual(self.ask("trig 4 0 6 5 3 -2 -1 4 9"), ["0"])
        self.assertEqual(self.ask("trig 5 100 6 90 95 99 101 0 0"), ["3"])

    def test_names(self):
        self.assertEqual(self.ask("name b66_004.wav", "name b66_1234.wav"), ["66 4", "66 1234"])
        for bad in ("b66_04.wav", "b_004.wav", "b66_004.txt", "b66_004.wav.bak", "../b66_004.wav", "x66_004.wav",
                    "b66004.wav", "b66_.wav", "B66_004.WAV", "b66_004", "b1234567890123_004.wav", "b"):
            self.assertEqual(self.ask("name " + bad), ["no"], bad)

    def test_clip_is_a_wav_file(self):
        h = bytes.fromhex(self.ask("header 16000 32000 245 1 200 7")[0])
        self.assertEqual(len(h), 512)
        sound = bytes(range(256)) * 125
        with wave.open(io.BytesIO(h + sound)) as w:
            self.assertEqual((w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()), (1, 2, 16000, 16000))
            self.assertEqual(w.readframes(16000), sound)
        self.assertEqual(self.ask("parse 32512 " + h.hex()), ["16000 32000 245 1 200 7 1000 24 200"])
        # Cut short by a power loss: the header still says nothing, the file's size does.
        h = self.ask("header 16000 0 -120 0 0 0")[0]
        self.assertEqual(self.ask("parse 16513 " + h)[0].split()[:3], ["16000", "16000", "-120"])
        self.assertEqual(self.ask("parse 511 " + h), ["no"])
        self.assertEqual(self.ask("parse 16512 " + "00" * 512), ["no"])
        self.assertEqual(self.ask("parse 960512 " + self.ask("header 48000 0 0 0 0 0")[0])[0].split()[6:8], ["10000", "234"])

    def test_boost(self):
        self.assertEqual(self.ask("boost 100 10", "boost 20000 10", "boost -20000 10"), ["1000", "32767", "-32768"])


if __name__ == "__main__":
    unittest.main()
