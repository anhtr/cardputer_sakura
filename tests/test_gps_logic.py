"""Tests for firmware/src/app/gps_logic.h (the GPS receiver's commands and
messages, and which satellites may be used, ADR 0039).

Compiles a tiny host program that answers one query per input line, so it runs
without a device. Skipped if no C++ compiler is installed. The positions are the
examples of the receiver's protocol document or made up, never a real one.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Input lines and what each prints:
#   valid <key> <value>     1 or 0
#   set <key> <value>       changes the settings the next lines use
#   cmds                    the commands for them, and the log text
#   nmea <body>             the whole command
#   query <cls> <id>        a binary query, in hex
#   coord <text> <hemi>     1e-7 degrees, or "bad"
#   at <ms>                 the time from here on
#   restart <quiet ms>      a new model
#   line <sentence>         ok, position or blocked (the reader must pass it first),
#                           or damaged
#   settle                  the receiver paused
#   fix                     valid held lat lon alt used dims time date mode
#   sats                    sys:id:elev:az:cn0:used ...
#   raws                    were the positions so far released, and how often judged
#   errs                    the error estimate
#   off                     GST is off
#   count                   blocked sentences, and whether others were seen in 3 s
#   info                    software | signals | antenna
#   raw <hex>               what the reader makes of these bytes
PROGRAM = r"""
#include <iostream>
#include <sstream>
#include <string>
#include "gps_logic.h"
using namespace gps_logic;
using std::string;
Key key(const string &n) {
    for (int k = 0; k < kKeys; k++) if (n == kKeyNames[k]) return (Key)k;
    return kKeys;
}
int main() {
    string l;
    Settings s;
    Model m;
    Reader r;
    uint32_t now = 1000;
    while (std::getline(std::cin, l)) {
        std::istringstream in(l);
        string cmd, a, b;
        in >> cmd;
        if (cmd == "valid") { double v; in >> a >> b; v = strtod(b.c_str(), nullptr); printf("%d\n", valid(key(a), v)); }
        else if (cmd == "set") { int v; in >> a >> v; put(s, key(a), v); }
        else if (cmd == "cmds") {
            char c[5][48];
            cmdSystems(c[0], 48, s); cmdWaasOnly(c[1], 48); cmdRate(c[2], 48, s.rate); cmdMotion(c[3], 48, s.motion);
            cmdSentences(c[4], 48, s);
            char d[40]; describe(d, 40, s);
            printf("%s|%s|%s|%s|%s|%s\n", c[0], c[1], c[2], c[3], c[4], d);
        }
        else if (cmd == "nmea") { in >> a; char o[64]; int n = frameNmea(o, 64, a.c_str()); o[n - 2] = 0; printf("%s\n", o); }
        else if (cmd == "query") {
            int c, i; in >> c >> i; uint8_t o[16]; int n = frameBinary(o, c, i, nullptr, 0);
            for (int k = 0; k < n; k++) printf("%02X", o[k]); printf("\n");
        }
        else if (cmd == "coord") { in >> a >> b; int32_t v; if (parseCoord(a.c_str(), b[0], v)) printf("%d\n", (int)v); else printf("bad\n"); }
        else if (cmd == "at") in >> now;
        else if (cmd == "restart") { uint32_t q; in >> q; m = Model(); m.restart(now, q); }
        else if (cmd == "line") {
            a = l.substr(5) + "\r\n";
            Reader::Event e = Reader::None;
            for (char c : a) { Reader::Event x = r.feed((uint8_t)c); if (x != Reader::None) e = x; }
            const char *names[] = {"ok", "position", "blocked"};
            if (e != Reader::Line) { m.damaged(); printf("damaged\n"); }
            else printf("%s\n", names[m.sentence(r.line(), now)]);
        }
        else if (cmd == "settle") m.settle(now);
        else if (cmd == "fix") {
            const Fix &f = m.fix;
            printf("%d %d %d %d %.2f %d %d %02d:%02d:%02d %04d-%02d-%02d %c %.3f\n", f.valid, m.held, (int)f.lat, (int)f.lon,
                   f.alt, f.used, f.dims, f.hour, f.minute, f.second, f.year, f.month, f.day, f.mode, f.speed);
        }
        else if (cmd == "sats") {
            Sat o[kMaxSats]; bool u[kMaxSats]; int n = m.satellites(o, u, now);
            for (int k = 0; k < n; k++) printf("%s:%d:%d:%d:%d:%d ", kSysNames[o[k].sys], o[k].id, o[k].elev, o[k].azim, o[k].cn0, u[k]);
            printf("\n");
        }
        else if (cmd == "raws") printf("%d %d\n", m.released, (int)m.verdicts);
        else if (cmd == "has") printf("%d\n", m.position);
        else if (cmd == "errs") printf("%.1f\n", m.fix.rms);
        else if (cmd == "off") m.dropErrors();
        else if (cmd == "count") printf("%d %d\n", (int)m.blocked, m.foreign(now, 3000));
        else if (cmd == "info") printf("%s|%s|%s\n", m.software, m.signals, m.antenna);
        else if (cmd == "raw") {
            in >> a; Reader x;
            for (size_t k = 0; k + 1 < a.size(); k += 2) {
                Reader::Event e = x.feed((uint8_t)strtoul(a.substr(k, 2).c_str(), nullptr, 16));
                if (e == Reader::Frame) printf("frame %02X %02X %d ", x.cls(), x.id(), x.length());
                if (e == Reader::Line) printf("line %s ", x.line());
                if (e == Reader::BadLine) printf("bad ");
            }
            printf("\n");
        }
    }
}
"""


def nmea(body):
    c = 0
    for ch in body:
        c ^= ord(ch)
    return f"line ${body}*{c:02X}"


@unittest.skipUnless(CXX, "no C++ compiler")
class GpsLogic(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        src = os.path.join(cls.dir, "t.cpp")
        cls.exe = os.path.join(cls.dir, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=gnu++17", "-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-I",
                        os.path.join(ROOT, "firmware/src/app"), src, "-o", cls.exe], check=True,
                       stderr=subprocess.DEVNULL)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def ask(self, *lines):
        r = subprocess.run([self.exe], input="\n".join(lines) + "\n", capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.split("\n")[:-1]

    # The systems ----------------------------------------------------------------

    def test_only_allowed_systems_can_be_switched_on(self):
        # Every setting there is: the mask never has a bit but GPS (0), Galileo
        # E1 (3) and SBAS (6), and SBAS only ever means WAAS.
        q = []
        for gps in (0, 1):
            for gal in (0, 1):
                for waas in (0, 1):
                    q += [f"set gps {gps}", f"set galileo {gal}", f"set waas {waas}", "cmds"]
        for out in self.ask(*q):
            systems, waas = out.split("|")[:2]
            self.assertEqual(int(systems.split(",")[1], 16) & ~0x49, 0)
            mask = int(waas.split(",")[2], 16)
            self.assertEqual([120 + b for b in range(32) if mask >> b & 1], [131, 133, 135, 138])
        self.assertEqual(self.ask("cmds")[0].split("|")[0], "PCAS04,9")

    def test_commands(self):
        out = self.ask("set rate 10", "set motion 3", "set vtg 2", "set gsv 5", "set waas 1", "cmds")[0].split("|")
        self.assertEqual(out[0], "PCAS04,49")
        self.assertEqual(out[2:], ["PCAS02,100", "PCAS11,3", "PCAS03,1,0,1,5,1,2,0,9,0,0,0,0,0,1", "gps+gal+waas 10Hz car"])
        # Checksums as in the protocol document's own examples.
        self.assertEqual(self.ask("nmea PCAS06,0", "nmea PCAS10,0", "nmea PCAS02,1000", "nmea PCAS11,0"),
                         ["$PCAS06,0*1B", "$PCAS10,0*1C", "$PCAS02,1000*2E", "$PCAS11,0*1D"])
        # len 0, class 06, id 0A: the sum is 0x0A060000.
        self.assertEqual(self.ask("query 6 10"), ["BACE0000060A0000060A"])

    def test_log_text_fits(self):
        out = self.ask("set waas 1", "set rate 10", "set motion 0", "cmds")[0].split("|")[-1]
        self.assertEqual(out, "gps+gal+waas 10Hz portable")
        self.assertLess(len(out), 40)

    def test_valid_values(self):
        good = ["gps 1", "rate 1", "rate 10", "motion 7", "gsv 0", "gsv 9", "fix_mode 3", "min_cn0 60", "min_elev 90", "max_sats 50"]
        bad = ["gps 2", "rate 3", "rate 0", "rate 20", "motion 8", "gsv 10", "gst -1", "fix_mode 0", "min_cn0 61",
               "min_elev -1", "min_elev 5.5", "min_sats 0", "rate nan", "nope 1"]
        self.assertEqual(self.ask(*("valid " + g for g in good)), ["1"] * len(good))
        self.assertEqual(self.ask(*("valid " + b for b in bad)), ["0"] * len(bad))

    # Messages -------------------------------------------------------------------

    def test_coordinates(self):
        self.assertEqual(self.ask("coord 3011.16504 N", "coord 12009.38696 W", "coord 0000.00001 S", "coord 18000.0 E",
                                  "coord 0000.0000 N"), ["301860840", "-1201564493", "-2", "1800000000", "0"])
        self.assertEqual(self.ask("coord 3011.16504 X", "coord 1 N", "coord 3060.0 N", "coord 99900.0 E", "coord 30a1.1 N"),
                         ["bad"] * 5)

    GGA = "GNGGA,025029.00,3011.16504,N,12009.38696,E,1,27,0.6,93.96,M,7.05,M,,"
    RMC = "GNRMC,025029.00,A,3011.16504,N,12009.38696,E,1.00,87.5,240625,,,A,V"

    def gsa(self, system, *ids):
        return nmea("GNGSA,A,3," + ",".join([str(i) for i in ids] + [""] * (12 - len(ids))) + f",1.1,0.6,0.9,{system}")

    def test_a_fix(self):
        out = self.ask("restart 0", nmea(self.GGA), self.gsa(1, 10, 12), self.gsa(3, 5), nmea(self.RMC), "fix", "settle", "fix")
        self.assertEqual(out[:4], ["position", "ok", "ok", "position"])
        self.assertTrue(out[4].startswith("0 0 0 0 "))  # not before the receiver paused
        self.assertEqual(out[5], "1 0 301860840 1201564493 93.96 27 3 02:50:29 2025-06-24 A 0.514")

    def test_the_next_fix_ends_the_last_one(self):
        later = self.RMC.replace("025029", "025030").replace(",A,3011", ",V,3011")
        out = self.ask("restart 0", nmea(self.RMC), self.gsa(1, 10), nmea(later), "fix", "settle", "fix")
        self.assertTrue(out[3].startswith("1 0 301860840"))
        self.assertTrue(out[4].startswith("0 0 0 0"))

    def test_protocol_document_examples(self):
        out = self.ask("restart 0", "line $GNGGA,025029.00,3011.16504,N,12009.38696,E,1,27,0.6,93.96,M,7.05,M,,*77",
                       "line $GNRMC,163422.00,V,2959.99950,N,12000.00035,E,0.91,0.00,300615,,,N,V*25",
                       "line $GPTXT,01,01,02,SW=URANUS6,V6.1.0.0*1F", "line $GPTXT,01,01,01,ANTENNA OK*35",
                       "line $GPTXT,01,01,02,SM=00000C81,GPS,BD2,GAL*02", "info",
                       "line $GPTXT,01,01,02,SW=URANUS6,V6.1.0.0*1E")
        self.assertEqual(out, ["position"] * 2 + ["ok"] * 3 + ["URANUS6,V6.1.0.0|00000C81,GPS,BD2,GAL|OK", "damaged"])

    def test_satellites(self):
        out = self.ask("restart 0", nmea(self.GGA), self.gsa(1, 10, 44), self.gsa(3, 10),
                       nmea("GPGSV,2,1,05,10,44,188,47,12,21,042,39,22,49,329,,23,,,35,1"), "sats",
                       nmea("GPGSV,2,2,05,44,30,210,41,1"), nmea("GAGSV,1,1,01,10,70,029,51,7"), "sats",
                       "at 13500", "sats")
        self.assertEqual(out[4], "")  # half a list doesn't count
        self.assertEqual(out[7].split(), ["GPS:10:44:188:47:1", "GPS:12:21:42:39:0", "GPS:22:49:329:0:0", "GPS:23:-1:-1:35:0",
                                          "WAAS:44:30:210:41:1", "Galileo:10:70:29:51:1"])
        self.assertEqual(out[8], "")  # not heard of for 12 s

    # The limit ------------------------------------------------------------------

    def test_other_systems_are_blocked(self):
        gsv = "{},1,1,01,10,44,188,47,1"
        q = ["restart 0"] + [nmea(gsv.format(t)) for t in ("GPGSV", "GAGSV", "GLGSV", "GBGSV", "BDGSV", "GQGSV", "GIGSV", "XXGSV")]
        # EGNOS (PRN 121) is no WAAS satellite; an empty list hears nothing.
        q += [nmea("GPGSV,1,1,01,34,10,090,30,1"), nmea("GBGSV,1,1,00,1"), "sats", "count"]
        out = self.ask(*q)
        self.assertEqual(out[:10], ["ok", "ok"] + ["blocked"] * 7 + ["ok"])
        self.assertEqual(out[10], "Galileo:10:44:188:47:0 ")
        self.assertEqual(out[11], "7 1")

    def test_a_position_from_other_systems_is_held_back(self):
        for system in (2, 4, 5, 6, 9):
            out = self.ask("restart 0", nmea(self.GGA), self.gsa(1, 10, 12), self.gsa(system, 8), nmea(self.RMC), "settle", "fix",
                           "at 5000", nmea(self.RMC.replace("025029", "025033")), self.gsa(1, 10, 12), self.gsa(system),
                           "settle", "fix")
            self.assertEqual(out[2:4], ["blocked", "blocked"])
            self.assertEqual(out[4], "0 1 0 0 nan 0 1 02:50:29 2025-06-24 N nan")
            self.assertTrue(out[-1].startswith("1 0 301860840"), out[-1])  # clean again

    def test_other_sbas_in_the_fix_is_held_back(self):
        ok = self.ask("restart 0", nmea(self.GGA), self.gsa(1, 10, 46), nmea(self.RMC), "settle", "fix")[-1]
        no = self.ask("restart 0", nmea(self.GGA), self.gsa(1, 10, 36), nmea(self.RMC), "settle", "fix")[-1]
        self.assertTrue(ok.startswith("1 0 "))
        self.assertTrue(no.startswith("0 1 "))

    def test_nothing_counts_while_the_limit_is_sent(self):
        out = self.ask("at 1000", "restart 2500", nmea(self.GGA), self.gsa(4, 8), nmea(self.RMC), "settle", "fix", "count",
                       "at 5000", nmea(self.RMC.replace("025029", "025033")), self.gsa(1, 10), "settle", "fix")
        self.assertEqual(out[:3], ["blocked"] * 3)
        self.assertTrue(out[3].startswith("0 0 0 0 nan 0 1 "))
        self.assertEqual(out[4], "0 1")  # not counted as a failure of the limit
        self.assertTrue(out[-1].startswith("1 0 301860840"))

    def fix(self, *between, rmc=None):
        return ["restart 0", nmea(self.GGA), *between, nmea(rmc or self.RMC), "settle"]

    def test_a_position_needs_its_satellites(self):
        # No GSA: nothing says whose satellites it was made with. Not at the
        # pause, not when the next fix begins.
        out = self.ask(*self.fix(), "fix", "raws", nmea(self.RMC.replace("025029", "025030")), "fix", "raws")
        self.assertTrue(out[2].startswith("0 0 0 0"))
        self.assertTrue(out[5].startswith("0 0 0 0"))
        self.assertEqual(out[6].split()[0], "0")
        # The GSA of the fix before doesn't count, and one that lists nobody neither.
        out = self.ask(*self.fix(self.gsa(1, 10)), "fix", nmea(self.RMC.replace("025029", "025030").replace("3011", "3012")),
                       "settle", "fix", self.gsa(1), "settle", "fix", self.gsa(1, 10), "settle", "fix")
        self.assertEqual([o.split()[2] for o in out if " " in o], ["301860840"] * 3 + ["302027507"])
        # A damaged sentence may have been another system's GSA.
        out = self.ask(*self.fix(self.gsa(1, 10), "line $GNGSA,A,3,08,,,,,,,,,,,,1.1,0.6,0.9,4*00"), "fix")
        self.assertEqual(out[2], "damaged")
        self.assertTrue(out[-1].startswith("0 0 0 0"))

    def test_raw_positions_wait_for_the_verdict(self):
        ok = self.ask(*self.fix(self.gsa(1, 10)), "raws")[-1]
        no = self.ask(*self.fix(self.gsa(1, 10), self.gsa(4, 8)), "raws")[-1]
        self.assertEqual((ok, no), ("1 2", "0 2"))  # the restart was the first

    def test_a_foreign_fix_takes_back_what_was_shown(self):
        out = self.ask(*self.fix(self.gsa(1, 10)), "fix", self.gsa(4, 8), "fix")
        self.assertTrue(out[3].startswith("1 0 301860840"))
        self.assertTrue(out[5].startswith("0 1 0 0"))

    def test_other_systems_own_sentences(self):
        for talker in ("GL", "GB", "BD", "GQ", "GI", "XX"):
            for body in (self.RMC, self.GGA):
                out = self.ask("restart 0", nmea(talker + body[2:]), self.gsa(1, 10), "settle", "fix")
                self.assertEqual(out[0], "blocked")
                self.assertTrue(out[-1].startswith("0 1 0 0"))
        out = self.ask(*self.fix(self.gsa(1, 10), rmc="GP" + self.RMC[2:]), "fix")
        self.assertTrue(out[-1].startswith("1 0 "))

    def test_satellite_numbers(self):
        # SBAS as 33 and up (this receiver) or as PRN; other numbers are nobody's.
        for sat, held in ((44, 0), (131, 0), (34, 1), (121, 1), (65, 1), (99, 1), (0, 1)):
            out = self.ask(*self.fix(self.gsa(1, 10, sat)), "fix")
            self.assertEqual(out[-1].split()[:2], [str(1 - held), str(held)], sat)
        self.assertEqual(self.ask("restart 0", self.gsa(3, 37))[0], "blocked")
        out = self.ask("restart 0", nmea("GPGSV,1,1,01,131,34,210,41,1"), "sats")
        self.assertEqual(out[1], "WAAS:44:34:210:41:0 ")

    def test_an_old_position_is_not_new(self):
        # The next fix has no RMC, or one that says there is no position.
        gga = self.GGA.replace("025029", "025030")
        out = self.ask(*self.fix(self.gsa(1, 10)), nmea(gga), self.gsa(1, 10), "settle", "raws",
                       nmea(gga.replace("025030", "025031")), "raws")
        self.assertEqual(out[-3:], ["1 2", "position", "0 3"])
        out = self.ask(*self.fix(self.gsa(1, 10)), nmea(gga.replace("E,1,27", "E,0,00")), self.gsa(1, 10),
                       nmea(self.RMC.replace("025029", "025030")), "settle", "fix")
        self.assertTrue(out[-1].startswith("0 0 "))

    def test_an_estimated_position_is_no_fix(self):
        # Shown, with its mode, but not what `position` waits for: a real fix.
        real = self.RMC
        f = real.split(",")
        f[12] = "E"
        kept = self.ask(*self.fix(self.gsa(1, 10), rmc=",".join(f)), "fix", "has")
        self.assertTrue(kept[-2].startswith("1 0 "))
        self.assertIn(" E ", kept[-2])
        self.assertEqual(kept[-1], "0")
        self.assertEqual(self.ask(*self.fix(self.gsa(1, 10)), "has")[-1], "1")

    def test_error_estimates_expire(self):
        gst = "GNGST,025029.00,1.3,,,,0.9,1.1,1.1"
        nxt = [nmea(self.RMC.replace("025029", "025038")), self.gsa(1, 10), "settle", "errs"]
        self.assertEqual(self.ask(*self.fix(self.gsa(1, 10), nmea(gst)), "errs")[-1], "1.3")
        self.assertEqual(self.ask(*self.fix(self.gsa(1, 10), nmea(gst)), "at 10000", *nxt)[-1], "1.3")
        self.assertEqual(self.ask(*self.fix(self.gsa(1, 10), nmea(gst)), "at 11000", *nxt)[-1], "nan")
        self.assertEqual(self.ask(*self.fix(self.gsa(1, 10), nmea(gst)), "off", *nxt)[-1], "nan")

    def test_a_list_with_a_gap_is_dropped(self):
        parts = [nmea(f"GPGSV,3,{k},09,{k:02d},44,188,47,1") for k in (1, 2, 3)]
        whole = self.ask("restart 0", *parts, "sats")[-1]
        self.assertEqual(whole.count("GPS"), 3)
        for lost in (0, 1, 2):
            rest = [p for k, p in enumerate(parts) if k != lost]
            self.assertEqual(self.ask("restart 0", *parts, *rest, "sats")[-1], whole)

    # The stream -----------------------------------------------------------------

    def test_reader(self):
        text = "$PCAS10,0*1C\r\n".encode().hex().upper()
        limit = "BACE0800060A" + "0420140500000000"
        total = (0x0A << 24) + (6 << 16) + 8 + 0x05142004
        limit += total.to_bytes(4, "little").hex()
        out = self.ask(f"raw {limit}{text}", f"raw 2450{text}", f"raw {limit[:-2]}FF{text}", f"raw BACEFFFF060A{text}",
                       "raw " + "24" + "41" * 120 + text, f"raw 24470102{text}")
        line = "line $PCAS10,0*1C "
        self.assertEqual(out, ["frame 06 0A 8 " + line, "bad " + line, line, line, "bad " + line, "bad " + line])


if __name__ == "__main__":
    unittest.main()
