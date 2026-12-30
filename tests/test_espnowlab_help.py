"""Checks ESP-NOW Lab's help texts (apps/espnowlab/help_*.txt): the format page_help.lua
takes apart, and that every item fits the screen beside the list."""
import os
import re
import textwrap
import unittest

APP = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "apps", "espnowlab")
ITEM = re.compile(r"=([^|\n]*)\|([^|\n]*)\|([^\n]*)\n([^=]*)")
WIDTH, LEFT, RIGHT = 26, 84, 240  # characters a line; the text's edges in pixels
BOTTOM, DRAWING = 124, 84         # the footer; where a drawing starts


def read(name):
    with open(os.path.join(APP, name), encoding="ascii") as f:  # the font has nothing else
        return f.read()


class EspNowLabHelp(unittest.TestCase):
    def setUp(self):
        self.page = read("page_help.lua")
        self.topics = re.findall(r'"(\w+)"', re.search(r"local TOPICS = \{(.*?)\}", self.page).group(1))
        self.items = [(t, *m) for t in self.topics[1:] for m in ITEM.findall(read("help_%s.txt" % t))]

    def test_every_page_has_a_help_text(self):
        names = re.findall(r'"([^"]+)"', re.search(r"local NAMES = \{(.*?)\}", self.page).group(1))
        self.assertEqual(len(names), len(self.topics))
        files = {f[5:-4] for f in os.listdir(APP) if re.fullmatch(r"help_\w+\.txt", f)}
        self.assertEqual(files, set(self.topics[1:]))
        # ? opens help page number (page + 2): the cheat sheet, START HERE, then the app's own order.
        order = re.findall(r'"(\w+)"', re.search(r"local ORDER = \{(.*?)\}", read("main.lua")).group(1))
        self.assertEqual(self.topics[2:-1], order[:-1])

    def test_nothing_is_lost_between_items(self):
        for t in self.topics[1:]:
            text = read("help_%s.txt" % t)
            self.assertEqual("".join("=%s|%s|%s\n%s" % m for m in ITEM.findall(text)), text, t)

    def test_every_setting_is_explained(self):
        rows = re.findall(r"^[\w\-\[]+\|([^|\n]+)\|\w+\|", read("main.lua"), re.M)
        self.assertEqual(len(rows), int(re.search(r"N_ITEMS = (\d+)", read("main.lua")).group(1)))
        self.assertEqual([i[1] for i in self.items if i[0] == "set"], [*rows, "HEARS YOU"])  # and the line below them

    def test_the_keys_in_the_help_are_the_apps_keys(self):
        rows = dict(re.findall(r"^([\w\-\[]+)\|([^|\n]+)\|\w+\|", read("main.lua"), re.M))
        self.assertEqual({k: i for i, k in ((i[1], i[2]) for i in self.items if i[0] == "set") if k}, rows)
        sheet = re.findall(r"([\w?\\]+):[\w ]+:\w+ ", re.sub(r'"\s*\.\. "', "", read("help_sheet.lua")).split("KEYS =")[1])
        self.assertEqual(sorted(sheet), sorted([*rows, "SPC", "DEL", "ENT", "?", r"\24\25", r"\27\26"]))

    def test_every_item_fits(self):
        drawings = set(re.findall(r"^  (\w+) = function\(y\)", self.page, re.M))
        for topic, label, keys, title, body in self.items:
            with self.subTest(topic=topic, label=label):
                self.assertTrue(0 < len(label) <= 13)
                wide = len(keys) * 6 + 1 if keys[:1].isupper() else len(keys) * 9
                self.assertLessEqual(LEFT + len(title) * 6 + wide, RIGHT)
                y, end = 25, BOTTOM
                for line in body.splitlines():
                    if line[0] == "~":
                        self.assertIn(line[1:], drawings)
                        end = DRAWING
                        continue
                    if line[0] == ">":
                        y, line = y + 12, line[1:]
                    lines = textwrap.wrap(line, WIDTH, break_long_words=False)
                    self.assertLessEqual(max(map(len, lines)), WIDTH)
                    y += 9 * len(lines)
                self.assertLessEqual(y, end)


if __name__ == "__main__":
    unittest.main()
