"""The device log's header and its row format must have the same number of
columns (firmware/src/app/device_log.cpp). Adding a column to one but not the
other would silently shift every value after it."""
import os
import re
import unittest

SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                   "firmware", "src", "app", "device_log.cpp")


def c_strings(text):
    """Joins adjacent C string literals, as the compiler does."""
    return "".join(re.findall(r'"((?:[^"\\]|\\.)*)"', text))


class DeviceLogColumnsTest(unittest.TestCase):
    def test_header_matches_row(self):
        src = open(SRC).read()
        header = c_strings(re.search(r'f\.print\(("boot,.*?)\);', src, re.S).group(1))
        row = c_strings(re.search(r'snprintf\(line, sizeof\(line\),\s*(".*?\\n")', src, re.S).group(1))
        names = header.rstrip("\\n").split(",")
        fields = re.findall(r"%[-+ #0]*\d*(?:\.\d+)?[a-z]", row)
        self.assertEqual(len(names), len(fields), (names, fields))
        for col in ("heap_free", "heap_min_minute", "heap_min_boot", "heap_largest", "backlight_avg"):
            self.assertIn(col, names)


if __name__ == "__main__":
    unittest.main()
