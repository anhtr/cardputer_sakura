"""Tests for firmware/src/app/home_logic.h: the home screen's tile grid moves,
Alt + letter keys, search matching and recent list (ADR 0029).

Compiles a small host program with the system C++ compiler, so it runs
without a device. Skipped if no compiler is installed.
"""
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SRC = os.path.join(ROOT, "firmware", "src")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Commands on stdin, one per line; answers on stdout, one line each:
#   move <sel> <n> <u|d|l|r>        -> new selection
#   keys <title>|<title>|...        -> one key per title ('-' for none)
#   match <title>|<query>           -> 1 or 0
#   recent <max> <a,b,...> <folder> -> new list, comma separated
#   toggle <a,b,...> <folder>       -> 1/0 then the new list
#   search <char> <queryLen>        -> starts typesIn (two digits)
#   pressed <held before> <held now> -> keys that just went down ('-' for none)
PROGRAM = r"""
#include <iostream>
#include <sstream>
#include "app/home_logic.h"
using namespace home;
static std::vector<std::string> split(const std::string &s, char sep) {
    std::vector<std::string> out; std::string cur; std::istringstream in(s);
    while (std::getline(in, cur, sep)) if (!cur.empty()) out.push_back(cur);
    return out;
}
static std::string join(const std::vector<std::string> &v) {
    std::string s; for (size_t i = 0; i < v.size(); i++) { if (i) s += ","; s += v[i]; }
    return s.empty() ? "-" : s;
}
int main() {
    std::string line;
    while (std::getline(std::cin, line)) {
        std::string cmd = line.substr(0, line.find(' '));
        std::string rest = line.substr(line.find(' ') + 1);
        std::istringstream in(rest);
        if (cmd == "move") {
            int sel, n; char d; in >> sel >> n >> d;
            Dir dir = d == 'u' ? Dir::Up : d == 'd' ? Dir::Down : d == 'l' ? Dir::Left : Dir::Right;
            std::cout << move(sel, n, dir) << "\n";
        } else if (cmd == "keys") {
            for (char k : hotkeys(split(rest, '|'))) std::cout << (k ? k : '-');
            std::cout << "\n";
        } else if (cmd == "match") {
            auto p = rest.find('|');
            std::cout << matches(rest.substr(0, p), rest.substr(p + 1)) << "\n";
        } else if (cmd == "recent") {
            size_t max; std::string list, folder; in >> max >> list >> folder;
            auto v = split(list == "-" ? "" : list, ',');
            pushRecent(v, folder, max);
            std::cout << join(v) << "\n";
        } else if (cmd == "toggle") {
            std::string list, folder; in >> list >> folder;
            auto v = split(list == "-" ? "" : list, ',');
            bool on = toggle(v, folder);
            std::cout << on << " " << join(v) << "\n";
        } else if (cmd == "pressed") {
            std::string before, now; in >> before >> now;
            if (before == "-") before.clear();
            if (now == "-") now.clear();
            auto v = newlyPressed(std::vector<char>(before.begin(), before.end()),
                                  std::vector<char>(now.begin(), now.end()));
            std::cout << (v.empty() ? std::string("-") : std::string(v.begin(), v.end())) << "\n";
        } else if (cmd == "search") {
            char c = rest[0]; size_t len = std::stoul(rest.substr(2));
            std::cout << startsSearch(c) << typesInSearch(c, len) << "\n";
        }
    }
}
"""

TILES = ["Favorites", "All apps", "Settings", "Games", "Tools", "Media",
         "Hardware", "Dev", "Other"]


@unittest.skipIf(CXX is None, "no C++ compiler")
class HomeLogicTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        src = os.path.join(cls.tmp, "t.cpp")
        cls.exe = os.path.join(cls.tmp, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++17", "-Wall", "-Werror", "-I", SRC, src, "-o", cls.exe],
                       check=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def ask(self, *lines):
        out = subprocess.run([self.exe], input="".join(l + "\n" for l in lines),
                             capture_output=True, text=True, check=True).stdout
        return out.splitlines()

    def test_left_right_walk_every_tile_and_wrap(self):
        self.assertEqual(self.ask("move 0 9 l", "move 8 9 r", "move 2 9 r"), ["8", "0", "3"])

    def test_up_down_stay_in_column_and_wrap(self):
        self.assertEqual(self.ask("move 1 9 d", "move 7 9 d", "move 1 9 u"), ["4", "1", "7"])

    def test_short_last_row(self):
        # 10 tiles: the 10th sits alone at the bottom left.
        self.assertEqual(self.ask("move 6 10 d", "move 9 10 d", "move 0 10 u"), ["9", "0", "9"])
        # Column 1 has no 4th row, so down from its 3rd row wraps to the top.
        self.assertEqual(self.ask("move 7 10 d", "move 2 10 u"), ["1", "8"])

    def test_hotkeys_for_todays_tiles(self):
        self.assertEqual(self.ask("keys " + "|".join(TILES)), ["fasgtmhdo"])

    def test_hotkey_skips_taken_letters_and_spaces(self):
        self.assertEqual(self.ask("keys " + "|".join(TILES + ["Smart home"])), ["fasgtmhdor"])
        self.assertEqual(self.ask("keys Aa|A a|aa"), ["a--"])

    def test_match_anywhere_ignoring_case(self):
        self.assertEqual(self.ask("match Memory Test|test", "match Memory Test|MEM",
                                  "match Notes|xyz", "match Dev|Devices"),
                         ["1", "1", "0", "0"])

    def test_search_keys(self):
        self.assertEqual(self.ask("search a 0", "search 7 0", "search ; 0",
                                  "search . 3", "search   0", "search   2"),
                         ["11", "11", "00", "00", "00", "01"])

    def test_overlapping_presses_type_each_key_once(self):
        # a down, b down, a up, b up: only "a" then "b", never "a" again.
        self.assertEqual(self.ask("pressed - a", "pressed a ab", "pressed ab b", "pressed b -"),
                         ["a", "b", "-", "-"])
        # The device lists held keys in key-position order, not press order.
        self.assertEqual(self.ask("pressed b ab"), ["a"])
        # Shift pressed while a key is held changes its case, not a new press.
        self.assertEqual(self.ask("pressed a A", "pressed - ab"), ["-", "ab"])
        # The same key twice in a row (released in between) types twice.
        self.assertEqual(self.ask("pressed - a", "pressed a -", "pressed - a"), ["a", "-", "a"])

    def test_recent_moves_to_front_without_duplicates(self):
        self.assertEqual(self.ask("recent 2 - notes", "recent 2 notes snake",
                                  "recent 2 snake,notes notes", "recent 2 snake,notes led"),
                         ["notes", "snake,notes", "notes,snake", "led,snake"])

    def test_toggle_favorite(self):
        self.assertEqual(self.ask("toggle - led", "toggle led,notes led"),
                         ["1 led", "0 notes"])


if __name__ == "__main__":
    unittest.main()
