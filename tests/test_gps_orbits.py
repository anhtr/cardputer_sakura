"""Host test for GPS orbit data (firmware/src/app/gps_orbits.h, ADR 0040): reading
NOAA's file, packing it for the receiver, and the copy on the SD card.

    python3 -m unittest discover -s tests
"""
import datetime
import gzip
import math
import os
import shutil
import struct
import subprocess
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

#   file <path> <piece>       reads a plain file in pieces of that size, then prints
#                             "<satellite> <reference time> <record in hex>" and a count
#   gz <hex>                  how many bytes the .gz header has, or bad
#   url <unix time> <back>    the address
#   aid <place> <lat10> <lon10> <gps s> <us>
#   cache <hex>               fetched and count, or bad
#   usable <toe> <now>
PROGRAM = r"""
#include <fstream>
#include <iostream>
#include <iterator>
#include <sstream>
#include <string>
#include "gps_orbits.h"
using namespace gps_orbits;
using std::string;
string hex(const uint8_t *p, int n) { string s; char b[3]; for (int i = 0; i < n; i++) snprintf(b, 3, "%02x", p[i]), s += b; return s; }
int main() {
    string l;
    while (std::getline(std::cin, l)) {
        std::istringstream in(l);
        string cmd, a;
        in >> cmd;
        if (cmd == "file") {
            size_t piece; in >> a >> piece;
            std::ifstream f(a, std::ios::binary);
            string t((std::istreambuf_iterator<char>(f)), {});
            Rinex r;
            for (size_t i = 0; i < t.size(); i += piece) r.feed(t.data() + i, std::min(piece, t.size() - i));
            for (int s = 1; s <= kSats; s++) if (r.record(s)) printf("%d %u %s\n", s, r.toe(s), hex(r.record(s), kRecord).c_str());
            printf("%d\n", r.count());
        } else if (cmd == "gz") {
            in >> a; GzipHead g; int n = 0; auto e = GzipHead::More;
            for (size_t k = 0; k + 1 < a.size() && e == GzipHead::More; k += 2, n++) e = g.feed((uint8_t)strtoul(a.substr(k, 2).c_str(), nullptr, 16));
            if (e == GzipHead::Done) printf("%d\n", n); else printf(e == GzipHead::Bad ? "bad\n" : "more\n");
        } else if (cmd == "url") { long t; int d; in >> t >> d; char b[96]; url(b, sizeof(b), t, d); printf("%s\n", b); }
        else if (cmd == "aid") {
            int p, y, x; uint32_t s, us; in >> p >> y >> x >> s >> us; uint8_t o[kAid]; aidIni(o, p, y, x, s, us); printf("%s\n", hex(o, kAid).c_str());
        } else if (cmd == "cache") {
            uint32_t f, n; string bad; in >> f >> n >> bad; uint8_t b[CacheHead::kSize]; CacheHead h; h.fetched = f; h.count = n; h.write(b);
            if (bad.size()) b[atoi(bad.c_str())] ^= 1;
            CacheHead g; if (g.read(b)) printf("%u %u\n", g.fetched, g.count); else printf("bad\n");
        } else if (cmd == "usable") { uint32_t t, n; in >> t >> n; printf("%d\n", usable(t, n)); }
        else if (cmd == "gps") { long t; in >> t; printf("%u\n", gpsTime(t)); }
    }
}
"""

# From NOAA's file for December 26, 2026 (public domain): two sets of satellite
# 1, and one of satellite 17.
HEADER = """\
     2.11           N: GPS NAV DATA                         RINEX VERSION / TYPE
teqc  2019Feb25     CORS-ADM Account    20261226 23:45:02UTCPGM / RUN BY / DATE
                                                            END OF HEADER
"""
SET_1_20H = """\
 1 26 12 26 20  0  0.0 9.923195466399D-05-7.389644451905D-12 0.000000000000D+00
    1.190000000000D+02 1.067500000000D+02 4.459471469172D-09 3.532196230951D-01
    5.524605512619D-06 2.460273914039D-03 9.384006261826D-06 5.153725103378D+03
    5.904000000000D+05 3.539025783539D-08-2.132512402376D+00 2.235174179077D-08
    9.555874286463D-01 1.918125000000D+02 1.624660247792D-01-8.069621846426D-09
   -7.821754378894D-11 1.000000000000D+00 2.450000000000D+03 0.000000000000D+00
    2.000000000000D+00 0.000000000000D+00-9.313225746155D-09 8.870000000000D+02
    5.832180000000D+05 4.000000000000D+00
"""
SET_1_22H = """\
 1 26 12 26 22  0  0.0 9.917840361595D-05-7.389644451905D-12 0.000000000000D+00
    1.200000000000D+02 1.196562500000D+02 4.418755487474D-09 1.402328467009D+00
    6.377696990967D-06 2.461596741341D-03 1.033954322338D-05 5.153730426788D+03
    5.976000000000D+05 2.793967723846D-08-2.132570440725D+00 4.470348358154D-08
    9.555868581083D-01 1.740000000000D+02 1.635052686164D-01-8.061764376274D-09
   -7.857470152314D-11 1.000000000000D+00 2.450000000000D+03 0.000000000000D+00
    2.000000000000D+00 0.000000000000D+00-9.313225746155D-09 8.880000000000D+02
    5.904280000000D+05 4.000000000000D+00
"""
SET_17_22H = """\
17 26 12 26 22  0  0.0-2.244799397886D-04-1.023181539495D-12 0.000000000000D+00
    1.000000000000D+01-1.143750000000D+01 4.788056584633D-09 2.405047022925D+00
   -3.557652235031D-07 1.245349016972D-02 8.849427103996D-06 5.153764539719D+03
    5.976000000000D+05 1.918524503708D-07 3.086900908213D+00 1.303851604462D-08
    9.555374187918D-01 2.022500000000D+02-1.025159650494D+00-7.914258232051D-09
   -7.182442034683D-10 1.000000000000D+00 2.450000000000D+03 0.000000000000D+00
    2.000000000000D+00 0.000000000000D+00-1.117587089539D-08 1.000000000000D+01
    5.904210000000D+05 4.000000000000D+00
"""
WEEK = 604800

# MSG-GPSEPH in the protocol specification: name, struct code, scale (power of
# two), and whether it is in half circles.
FIELDS = [
    ("check", "I", 0, 0), ("sqrta", "I", -19, 0), ("e", "I", -33, 0), ("w", "i", -31, 1), ("m0", "i", -31, 1),
    ("i0", "i", -31, 1), ("om0", "i", -31, 1), ("omdot", "i", -43, 1), ("dn", "h", -43, 1), ("idot", "h", -43, 1),
    ("cuc", "h", -29, 0), ("cus", "h", -29, 0), ("crc", "h", -5, 0), ("crs", "h", -5, 0), ("cic", "h", -29, 0),
    ("cis", "h", -29, 0), ("toe", "H", 4, 0), ("wn", "H", 0, 0), ("toc", "I", 4, 0), ("af0", "i", -31, 0),
    ("af1", "h", -43, 0), ("af2", "b", -55, 0), ("tgd", "b", -31, 0), ("iodc", "H", 0, 0), ("ura", "B", 0, 0),
    ("health", "B", 0, 0), ("svid", "B", 0, 0), ("valid", "B", 0, 0), ("res", "H", 0, 0)]


def unpack(hexes):
    raw = struct.unpack("<" + "".join(f[1] for f in FIELDS), bytes.fromhex(hexes))
    return {n: v * 2.0**s * (math.pi if half else 1) for (n, _, s, half), v in zip(FIELDS, raw)}


def where(r, tow):
    """The satellite's place in meters from the Earth's middle, turning with it:
    the usual equations of the GPS interface specification (IS-GPS-200, table 20-IV)."""
    mu, turn = 3.986005e14, 7.2921151467e-5
    a = r["sqrta"]**2
    t = tow - r["toe"]
    m = r["m0"] + (math.sqrt(mu / a**3) + r["dn"]) * t
    ecc = m
    for _ in range(20):
        ecc = m + r["e"] * math.sin(ecc)
    phi = math.atan2(math.sqrt(1 - r["e"]**2) * math.sin(ecc), math.cos(ecc) - r["e"]) + r["w"]
    s2, c2 = math.sin(2 * phi), math.cos(2 * phi)
    u = phi + r["cus"] * s2 + r["cuc"] * c2
    d = a * (1 - r["e"] * math.cos(ecc)) + r["crs"] * s2 + r["crc"] * c2
    i = r["i0"] + r["idot"] * t + r["cis"] * s2 + r["cic"] * c2
    om = r["om0"] + (r["omdot"] - turn) * t - turn * r["toe"]
    x, y = d * math.cos(u), d * math.sin(u)
    return (x * math.cos(om) - y * math.cos(i) * math.sin(om), x * math.sin(om) + y * math.cos(i) * math.cos(om),
            y * math.sin(i))


@unittest.skipUnless(CXX, "no C++ compiler")
class GpsOrbits(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        src = os.path.join(cls.dir, "t.cpp")
        cls.exe = os.path.join(cls.dir, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=gnu++17", "-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-I",
                        os.path.join(ROOT, "firmware/src/app"), src, "-o", cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def ask(self, *lines):
        r = subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.split("\n")[:-1]

    def read(self, text, piece=1000):
        path = os.path.join(self.dir, "nav")
        with open(path, "w") as f:
            f.write(text)
        out = self.ask(f"file {path} {piece}")
        recs = {}
        for line in out[:-1]:
            sat, toe, h = line.split()
            recs[int(sat)] = (int(toe), h)
        self.assertEqual(int(out[-1]), len(recs))
        return recs

    def test_the_numbers_survive(self):
        recs = self.read(HEADER + SET_1_20H + SET_17_22H)
        self.assertEqual(sorted(recs), [1, 17])
        r = unpack(recs[17][1])
        want = dict(sqrta=5153.764539719, e=1.245349016972e-2, w=-1.025159650494, m0=2.405047022925, i0=.9555374187918,
                    om0=3.086900908213, omdot=-7.914258232051e-9, dn=4.788056584633e-9, idot=-7.182442034683e-10,
                    cuc=-3.557652235031e-7, cus=8.849427103996e-6, crc=202.25, crs=-11.4375, cic=1.918524503708e-7,
                    cis=1.303851604462e-8, toe=597600, wn=2450 % 1024, toc=597600, af0=-2.244799397886e-4,
                    af1=-1.023181539495e-12, af2=0, tgd=-1.117587089539e-8, iodc=10, ura=0, health=0, svid=17, valid=3, res=0)
        for name, _, scale, half in FIELDS[1:]:
            self.assertAlmostEqual(r[name], want[name], delta=0.51 * 2.0**scale * (math.pi if half else 1), msg=name)
        self.assertEqual(recs[17][0], 2450 * WEEK + 597600)
        words = struct.unpack("<18I", bytes.fromhex(recs[17][1]))
        self.assertEqual(words[0], sum(words[1:]) % 2**32)

    def test_two_sets_give_the_same_place(self):
        # Halfway between two sets both say where the satellite is, so any number in
        # the wrong field or with the wrong scale shows.
        a, b = (unpack(self.read(HEADER + s)[1][1]) for s in (SET_1_20H, SET_1_22H))
        pa, pb = where(a, 594000), where(b, 594000)
        self.assertLess(math.dist(pa, pb), 10)
        self.assertAlmostEqual(math.hypot(*pa) / 1e6, 26.56, delta=0.15)

    def test_the_newest_set_counts_in_any_order(self):
        for text in (SET_1_20H + SET_1_22H, SET_1_22H + SET_1_20H):
            self.assertEqual(self.read(HEADER + text)[1][0], 2450 * WEEK + 597600)

    def test_pieces_of_any_size(self):
        text = HEADER + SET_1_20H + SET_1_22H + SET_17_22H
        whole = self.read(text)
        for piece in (1, 7, 80, 81, 100000):
            self.assertEqual(self.read(text, piece), whole)
        self.assertEqual(self.read(text.replace("\n", "\r\n")), whole)

    def test_a_sick_satellite_is_left_out(self):
        sick = SET_1_22H.replace("2.000000000000D+00 0.000000000000D+00", "2.000000000000D+00 6.300000000000D+01")
        self.assertNotEqual(sick, SET_1_22H)
        self.assertEqual(sorted(self.read(HEADER + SET_1_20H + sick + SET_17_22H)), [17])

    def test_nonsense_is_left_out(self):
        whole = HEADER + SET_1_22H + SET_17_22H
        self.assertEqual(sorted(self.read(whole.replace("5.153730426788D+03", "5.153730426788D+02"))), [17])
        self.assertEqual(sorted(self.read(whole.replace("5.153730426788D+03", " " * 18))), [17])
        self.assertEqual(sorted(self.read(whole.replace("1.740000000000D+02", "1.740000000000D+09"))), [17])
        self.assertEqual(sorted(self.read(HEADER + "33" + SET_1_22H[2:] + SET_17_22H)), [17])
        self.assertEqual(sorted(self.read(HEADER + SET_1_22H[:300] + "\n" + SET_17_22H)), [17])  # cut short
        self.assertEqual(self.read(SET_1_22H), {})                                            # no header
        self.assertEqual(self.read(whole.replace("     2.11           N", "     3.04           N")), {})
        self.assertEqual(self.read(whole.replace("N: GPS", "G: GLO")), {})                    # GLONASS
        self.assertEqual(self.read("<html>\n" * 50), {})
        self.assertEqual(self.read(""), {})

    def test_gzip_header(self):
        body = gzip.compress(b"x", mtime=0)
        self.assertEqual(self.ask("gz " + body.hex()), ["10"])
        plain = bytes([0x1F, 0x8B, 8])
        cases = {
            plain + bytes([8]) + bytes(6) + b"brdc3600.26n\0": 23,           # a name, as NOAA's have
            plain + bytes([4]) + bytes(6) + b"\x03\0abc": 15,                 # an extra field
            plain + bytes([4]) + bytes(6) + b"\0\0": 12,
            plain + bytes([0x1E]) + bytes(6) + b"\x01\0a" + b"n\0" + b"c\0" + b"12": 19,
        }
        for head, n in cases.items():
            self.assertEqual(self.ask("gz " + (head + b"\x55\x55").hex()), [str(n)])
            self.assertEqual(self.ask("gz " + head[:-1].hex()), ["more"])
        self.assertEqual(self.ask("gz 3c68746d6c3e"), ["bad"])

    def test_addresses(self):
        t = int(datetime.datetime(2027, 1, 1, 0, 30, tzinfo=datetime.timezone.utc).timestamp())
        base = "https://noaa-cors-pds.s3.amazonaws.com/rinex/"
        self.assertEqual(self.ask(f"url {t} 0", f"url {t} 1"),
                         [base + "2027/001/brdc0010.27n.gz", base + "2026/365/brdc3650.26n.gz"])

    def test_time_and_place(self):
        # The place is in the South Pacific, far from any land.
        now = int(datetime.datetime(2026, 12, 26, 22, 0, tzinfo=datetime.timezone.utc).timestamp())
        gps = int(self.ask(f"gps {now}")[0])
        self.assertEqual(gps, 2450 * WEEK + 597600 + 18)
        out = [bytes.fromhex(h) for h in self.ask(f"aid 1 -489 -1234 {gps} 250000", f"aid 0 -489 -1234 {gps} 0")]
        lat, lon, alt, tow, bias, pvar, tvar, fvar, res, week, src, flags = struct.unpack("<4d4fIHBB", out[0])
        self.assertEqual((lat, lon, alt, tow, week, flags), (-48.9, -123.4, 0, 597618.25, 2450, 0x63))
        self.assertEqual(math.sqrt(pvar), 30000)
        self.assertAlmostEqual(math.sqrt(tvar) / 299792458, 1, places=5)
        self.assertEqual((bias, fvar, res, src), (0, 0, 0, 0))
        lat, lon = struct.unpack("<2d", out[1][:16])
        self.assertEqual((lat, lon, out[1][55]), (0, 0, 0x62))  # no place: not a word of it

    def test_the_copy_on_the_card(self):
        self.assertEqual(self.ask("cache 1482357618 31"), ["1482357618 31"])
        for bad in ("cache 1482357618 0", "cache 1482357618 33", "cache 1482357618 31 0", "cache 1482357618 31 5",
                    "cache 1482357618 31 9"):
            self.assertEqual(self.ask(bad), ["bad"])

    def test_how_long_a_set_is_good(self):
        toe = 2450 * WEEK
        self.assertEqual(self.ask(*(f"usable {toe} {toe + h * 3600}" for h in (-5, -2, 0, 3, 5))), ["0", "1", "1", "1", "0"])


if __name__ == "__main__":
    unittest.main()
