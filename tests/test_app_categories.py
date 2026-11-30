"""Tests for app categories in tools/pack_apps.py.

Run: python3 -m unittest discover -s tests
"""
import contextlib
import io
import os
import sys
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.join(ROOT, "tools"))
import pack_apps  # noqa: E402

ALLOWED = pack_apps.load_categories()


def category_of(text):
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "main.lua")
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        return pack_apps.declared_category(path, "test", ALLOWED)


def fails(text):
    with contextlib.redirect_stderr(io.StringIO()):
        with unittest.TestCase().assertRaises(SystemExit):
            category_of(text)
    return True


class Categories(unittest.TestCase):
    def test_list(self):
        self.assertEqual(ALLOWED, ["games", "tools", "media", "hardware", "dev", "other"])

    def test_third_line(self):
        self.assertEqual(category_of("-- Snake\n-- version: 0.1\n-- category: games\n"), "games")

    def test_case_and_spacing(self):
        self.assertEqual(category_of("-- X\n--category:Tools\n"), "tools")

    def test_unknown_name_fails(self):
        self.assertTrue(fails("-- X\n-- version: 0.1\n-- category: radio\n"))

    def test_missing_fails(self):
        self.assertTrue(fails("-- X\n-- version: 0.1\nprint(1)\n-- category: games\n"))

    def test_every_app_has_a_category(self):
        apps = os.path.join(ROOT, "apps")
        for app in pack_apps.app_dirs(apps):
            with self.subTest(app=app):
                self.assertIn(pack_apps.declared_category(
                    os.path.join(apps, app, "main.lua"), app, ALLOWED), ALLOWED)


if __name__ == "__main__":
    unittest.main()
