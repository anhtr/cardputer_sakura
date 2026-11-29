"""Sanity checks for launcher/partitions.csv (the launcher's flash layout).

The device has 8 MB of flash. The launcher's slot (app0, subtype test) must
be 64 KB aligned, and the free space between it and coredump is what the
launcher hands out to Sakura and other firmwares at runtime.
"""
import csv
import os
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CSV = os.path.join(ROOT, "launcher", "partitions.csv")
FLASH = 8 * 1024 * 1024


def rows():
    out = []
    with open(CSV, newline="") as f:
        for row in csv.reader(f):
            if not row or row[0].strip().startswith("#"):
                continue
            name, ptype, subtype, offset, size = [c.strip() for c in row[:5]]
            out.append((name, ptype, subtype, int(offset, 0), int(size, 0)))
    return out


class LauncherPartitions(unittest.TestCase):
    def setUp(self):
        self.rows = rows()
        self.by_name = {r[0]: r for r in self.rows}

    def test_required_entries(self):
        for name in ["nvs", "otadata", "app0", "coredump"]:
            self.assertIn(name, self.by_name)
        self.assertEqual(self.by_name["app0"][1:3], ("app", "test"))
        self.assertEqual(self.by_name["otadata"][4], 0x2000)

    def test_fits_flash_without_overlaps(self):
        spans = sorted((off, off + size, name) for name, _, _, off, size in self.rows)
        self.assertGreaterEqual(spans[0][0], 0x9000, "overlaps bootloader or table")
        for (a0, a1, an), (b0, b1, bn) in zip(spans, spans[1:]):
            self.assertLessEqual(a1, b0, "%s overlaps %s" % (an, bn))
        self.assertLessEqual(spans[-1][1], FLASH)
        for name, _, _, off, size in self.rows:
            self.assertEqual(off % 0x1000, 0, name)
            self.assertEqual(size % 0x1000, 0, name)

    def test_launcher_slot(self):
        _, _, _, off, size = self.by_name["app0"]
        self.assertEqual(off % 0x10000, 0)
        self.assertEqual(size % 0x10000, 0)

    def test_room_for_sakura(self):
        # Free space after the launcher, before the next entry.
        app0_end = self.by_name["app0"][3] + self.by_name["app0"][4]
        nxt = min(off for _, _, _, off, _ in self.rows if off >= app0_end)
        self.assertGreaterEqual(nxt - app0_end, 3 * 1024 * 1024,
                                "less than 3 MB of free flash for Sakura")


if __name__ == "__main__":
    unittest.main()
