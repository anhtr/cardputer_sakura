"""firmware/src/app/espnow_logic.h: the speeds, addresses and waiting messages of
ESP-NOW for apps (ADR 0052). Skipped without a C++ compiler."""
import os
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

CODE = r"""
#include <cassert>
#include <cstdio>
#include <deque>
#include <string>
#include <vector>
#include "firmware/src/app/espnow_logic.h"
using namespace espnow_logic;

int main() {
    // Every speed is found by name and by what the receiver reports.
    for (int k = 0; k < kRateCount; k++) {
        assert(rateByName(kRates[k].name) == k);
        int c = kRates[k].code;
        assert(rateOfReceived(c >= 0x10, c >= 0x10 ? 0 : c, c & 15) == k);
    }
    assert(rateByName("3") < 0 && rateByName("") < 0);
    assert(rateOfReceived(0, 5, 0) == rateByName("2") && rateOfReceived(0, 7, 0) == rateByName("11"));
    assert(rateOfReceived(0, 4, 0) < 0 && rateOfReceived(1, 0, 32) < 0);

    uint8_t a[6];
    char out[18];
    assert(parseAddr("a0:B1:c2:D3:e4:0f", a));
    formatAddr(a, out);
    assert(std::string(out) == "A0:B1:C2:D3:E4:0F");
    for (const char *bad : {"", "A", "A0", "A0:B1:C2:D3:E4", "A0:B1:C2:D3:E4:F", "A0:B1:C2:D3:E4:F5:", "A0-B1-C2-D3-E4-F5", "G0:B1:C2:D3:E4:F5"})
        assert(!parseAddr(bad, a));

    // The inbox against a plain queue, with sizes that wrap in every way.
    std::vector<uint8_t> mem(kInboxCap + 8, 0xAA);
    Inbox in;
    in.use(mem.data(), kInboxCap);
    std::deque<std::vector<uint8_t>> want;
    size_t used = 0;
    unsigned seed = 1, full = 0;
    auto rnd = [&](unsigned n) { seed = seed * 1103515245u + 12345u; return (seed >> 8) % n; };
    for (int step = 0; step < 200000; step++) {
        if (rnd(2)) {
            std::vector<uint8_t> d(1 + rnd(rnd(4) ? 60 : kMaxData));
            for (auto &x : d) x = (uint8_t)rnd(256);
            Meta m{};
            m.len = (uint16_t)d.size();
            m.us  = (uint32_t)step;
            bool fits = used + sizeof(Meta) + d.size() <= kInboxCap;
            assert(in.push(m, d.data()) == fits);
            if (fits) want.push_back(d), used += sizeof(Meta) + d.size();
            else full++;
        } else if (want.empty()) {
            Meta m;
            uint8_t b[1];
            assert(in.next() == -1 && !in.pop(m, b));
        } else {
            std::vector<uint8_t> d(want.front().size());
            assert(in.next() == (int)d.size());
            Meta m;
            assert(in.pop(m, d.data()) && d == want.front() && m.len == d.size());
            used -= sizeof(Meta) + d.size();
            want.pop_front();
        }
    }
    assert(full > 100);
    for (int k = 0; k < 8; k++) assert(mem[kInboxCap + k] == 0xAA);
    Meta big{};
    big.len = kMaxData + 1;
    assert(!in.push(big, mem.data()));

    uint8_t msg[20];
    fillBurst(msg, 20, (const uint8_t *)"HEAD", 4);
    numberBurst(msg, 4, 0x1234);
    assert(!memcmp(msg, "HEAD\x34\x12\x06\x07", 8) && msg[19] == 19);
    puts("ok");
}
"""


class EspNowLogic(unittest.TestCase):
    @unittest.skipIf(CXX is None, "no C++ compiler")
    def test_logic(self):
        with tempfile.TemporaryDirectory() as tmp:
            src, exe = os.path.join(tmp, "t.cpp"), os.path.join(tmp, "t")
            with open(src, "w") as f:
                f.write(CODE)
            subprocess.run([CXX, "-std=c++17", "-O1", "-Wall", "-Wextra", "-Werror", "-I", ROOT, "-o", exe, src], check=True)
            out = subprocess.run([exe], capture_output=True, text=True)
        self.assertEqual((out.returncode, out.stdout), (0, "ok\n"), out.stderr)

    def test_the_app_and_the_firmware_agree_on_the_speeds(self):
        with open(os.path.join(ROOT, "firmware/src/app/espnow_logic.h")) as f:
            codes = {n: int(c, 16) for n, c in re.findall(r'\{"([\d.n]+)", (0x\w+),', f.read())}
        with open(os.path.join(ROOT, "apps/espnowlab/main.lua")) as f:
            app = f.read()
        names = re.findall(r'"([\d.n]+)"', re.search(r"^RATES = \{(.*)\}", app, re.M).group(1))
        mine = [int(c) for c in re.search(r"^CODES = \{(.*)\}", app, re.M).group(1).split(",")]
        self.assertEqual([codes[n] for n in names], mine)


if __name__ == "__main__":
    unittest.main()
