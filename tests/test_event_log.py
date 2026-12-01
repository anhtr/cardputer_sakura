"""Tests for firmware/src/app/event_format.h (the event log's CSV rows, ADR 0021).

Compiles a tiny host program with the system C++ compiler. Skipped if there
is none.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

PROGRAM = r"""
#include <stdio.h>
#include <string.h>
#include "event_format.h"
int main() {
    char detail[] = "My, \"home\"\nnet";
    events::sanitize(detail);
    char line[200];
    fputs(events::kHeader, stdout);
    events::Row a{42, 1234, 0, "screen_off", "", "0.10.261201001", "launcher", ""};
    if (events::formatRow(line, sizeof(line), a)) fputs(line, stdout);
    events::Row b{42, 98765, 1764547200, "wifi_connected", detail, "0.10.261201001",
                  "app:snake", "0.3.261130002"};
    if (events::formatRow(line, sizeof(line), b)) fputs(line, stdout);
    char tiny[10];
    printf("%d\n", events::formatRow(tiny, sizeof(tiny), b));
}
"""


@unittest.skipUnless(CXX, "no C++ compiler")
class EventLogFormatTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        src = os.path.join(cls.tmp, "t.cpp")
        exe = os.path.join(cls.tmp, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++17", "-I", os.path.join(ROOT, "firmware", "src", "app"),
                        src, "-o", exe], check=True)
        cls.lines = subprocess.run([exe], check=True, capture_output=True,
                                   text=True).stdout.splitlines()

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def test_rows_match_header(self):
        header, a, b = self.lines[0], self.lines[1], self.lines[2]
        self.assertEqual(header.split(","), ["boot", "uptime_ms", "utc", "event", "detail",
                                             "fw_version", "activity", "app_version"])
        self.assertEqual(a.split(","), ["42", "1234", "", "screen_off", "", "0.10.261201001",
                                        "launcher", ""])
        self.assertEqual(b.split(","), ["42", "98765", "2025-12-01T00:00:00Z", "wifi_connected",
                                        "My   home  net", "0.10.261201001", "app:snake",
                                        "0.3.261130002"])

    def test_too_small_buffer_writes_nothing(self):
        self.assertEqual(self.lines[3], "0")


if __name__ == "__main__":
    unittest.main()
