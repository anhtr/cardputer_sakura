"""Tests for the "-- network:" header line in tools/pack_apps.py (ADR 0017).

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


def network_of(text):
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "main.lua")
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        return pack_apps.declared_network(path, "test")


class Network(unittest.TestCase):
    def test_default_is_none(self):
        self.assertEqual(network_of("-- X\n-- version: 0.1\n-- category: games\n"), "none")

    def test_levels(self):
        for level in ("none", "wifi", "https"):
            self.assertEqual(network_of("-- X\n-- category: tools\n-- network: %s\n" % level), level)

    def test_case_and_spacing(self):
        self.assertEqual(network_of("-- X\n--network:HTTPS\n"), "https")

    def test_only_in_the_header(self):
        self.assertEqual(network_of("-- X\nprint(1)\n-- network: wifi\n"), "none")

    def test_unknown_level_fails(self):
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                network_of("-- X\n-- network: bluetooth\n")

    def test_apps_in_repo_parse(self):
        apps = os.path.join(ROOT, "apps")
        for app in pack_apps.app_dirs(apps):
            pack_apps.declared_network(os.path.join(apps, app, "main.lua"), app)
        self.assertEqual(pack_apps.declared_network(os.path.join(apps, "batlog", "main.lua"),
                                                    "batlog"), "wifi")


if __name__ == "__main__":
    unittest.main()
