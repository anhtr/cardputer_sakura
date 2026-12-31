"""Checks MeshCore's help texts (apps/meshcore/help_*.txt): the format page_help.lua
takes apart, and that every item fits the screen beside the list."""
import os
import re
import textwrap
import unittest

APP = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "apps", "meshcore")
ITEM = re.compile(r"=([^|\n]*)\|([^|\n]*)\|([^\n]*)\n([^=]*)")
WIDTH, LEFT, RIGHT = 26, 84, 240  # characters a line; the text's edges in pixels
BOTTOM, DRAWING = 124, 84         # the footer; where a drawing starts


def read(name):
    with open(os.path.join(APP, name), encoding="ascii" if name.startswith("help") else "utf-8") as f:  # the font has nothing else
        return f.read()


class MeshCoreHelp(unittest.TestCase):
    def setUp(self):
        self.page = read("page_help.lua")
        self.topics = re.findall(r'"(\w+)"', re.search(r"local TOPICS = \{(.*?)\}", self.page).group(1))
        self.items = [(t, *m) for t in self.topics[1:] for m in ITEM.findall(read("help_%s.txt" % t))]

    def test_every_page_has_a_help_text(self):
        names = re.findall(r'"([^"]+)"', re.search(r"local NAMES = \{(.*?)\}", self.page).group(1))
        self.assertEqual(len(names), len(self.topics))
        files = {f[5:-4] for f in os.listdir(APP) if re.fullmatch(r"help_\w+\.txt", f)}
        self.assertEqual(files, set(self.topics[1:]))
        # ? opens the help page of the page on screen: main.lua knows their numbers.
        at = dict(re.findall(r"(\w+) = (\d)", re.search(r"helpAt = \(\{(.*?)\}\)", read("main.lua")).group(1)))
        order = re.findall(r'"(\w+)"', re.search(r"local ORDER = \{(.*?)\}", read("main.lua")).group(1))
        for page in order[:-1]:
            self.assertEqual(self.topics[int(at[page]) - 1], page)

    def test_nothing_is_lost_between_items(self):
        for t in self.topics[1:]:
            text = read("help_%s.txt" % t)
            self.assertEqual("".join("=%s|%s|%s\n%s" % m for m in ITEM.findall(text)), text, t)

    def test_the_rows_of_me_are_explained(self):
        rows = dict(re.findall(r'row\(\d+, (?:nil|"(\w)"), "([A-Z]+)"', read("page_me.lua")))
        labels = re.findall(r'row\(\d+, (?:nil|"\w"), "([A-Z]+)"', read("page_me.lua"))
        items = {i[1]: i[2] for i in self.items if i[0] == "me"}
        for label in labels:
            if label != "HEARD":
                self.assertIn(label, items)
        for key, label in rows.items():
            if key:
                self.assertEqual(items[label], key)

    def test_every_item_fits(self):
        drawings = set(re.findall(r"^  (\w+) = function\(y\)", self.page, re.M))
        for topic, label, keys, title, body in self.items:
            with self.subTest(topic=topic, label=label):
                self.assertTrue(0 < len(label) <= 13)
                self.assertEqual(title, title.strip())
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
