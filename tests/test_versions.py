"""Tests for tools/versions.py, the release numbering CI depends on.

Run: python3 -m unittest discover -s tests
These run on any computer (Python 3 and git only), so the numbering logic can
be checked without a device. CI runs them before building.
"""
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import versions  # noqa: E402

TODAY = 261129


def git(root, *args):
    subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)


class NextCode(unittest.TestCase):
    def test_first_build_of_a_day(self):
        self.assertEqual(versions.next_code(261128010, TODAY), 261129001)

    def test_next_build_same_day(self):
        self.assertEqual(versions.next_code(261129001, TODAY), 261129002)

    def test_clock_behind_never_goes_backwards(self):
        self.assertEqual(versions.next_code(261130005, TODAY), 261130006)

    def test_no_previous_release(self):
        self.assertEqual(versions.next_code(0, TODAY), 261129001)

    def test_more_than_999_builds_fails(self):
        with self.assertRaises(SystemExit):
            versions.next_code(261129999, TODAY)


class ParsePrev(unittest.TestCase):
    def test_missing(self):
        self.assertEqual(versions.parse_prev({}, "fw"), (0, 0, ""))

    def test_old_numbering_maps_to_legacy(self):
        self.assertEqual(versions.parse_prev({"fw": "10"}, "fw"),
                         (10, versions.LEGACY_CODE, versions.LEGACY_NAME))

    def test_new_numbering(self):
        kv = {"fw": "261129001", "fw_name": "0.2.261129001"}
        self.assertEqual(versions.parse_prev(kv, "fw"), (261129001, 261129001, "0.2.261129001"))

    def test_bad_name_is_replaced(self):
        kv = {"fw": "261129001", "fw_name": "junk"}
        self.assertEqual(versions.parse_prev(kv, "fw")[2], "0.0.261129001")


class Compute(unittest.TestCase):
    """compute() against a throwaway git repo shaped like this one."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        git(self.root, "init", "-q")
        git(self.root, "config", "user.email", "test@example.com")
        git(self.root, "config", "user.name", "test")
        self.write("VERSION", "fw=0.2\napps=0.1\nlauncher=0.1\n")
        self.write("firmware/src/main.cpp", "int x;\n")
        self.write("launcher/sakura/x.cpp", "int x;\n")
        self.write("apps/hello/main.lua", "-- Hello\n-- version: 0.1\n")
        self.write("apps/snake/main.lua", "-- Snake\n-- version: 0.3\n")
        self.sha = self.commit()
        self.prev = {"fw": "261129001", "fw_name": "0.2.261129001",
                     "apps": "261129001", "apps_name": "0.1.261129001",
                     "launcher": "261129001", "launcher_name": "0.1.261129001", "sha": self.sha}
        self.prev_apps = {"hello": "0.1.261129001", "snake": "0.3.261129001"}

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, rel, text):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)

    def commit(self):
        git(self.root, "add", "-A")
        git(self.root, "commit", "-q", "-m", "x", "--allow-empty")
        r = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.root,
                           check=True, capture_output=True, text=True)
        return r.stdout.strip()

    def compute(self, today=TODAY):
        return versions.compute(self.root, self.prev, self.prev_apps, today)

    def test_nothing_changed_keeps_versions_and_does_not_ship(self):
        env, per_app = self.compute()
        self.assertEqual(env["FW_VERSION"], "261129001")
        self.assertEqual(env["APPS_VERSION"], "261129001")
        self.assertEqual(env["SHIP"], "0")
        self.assertEqual(per_app, self.prev_apps)

    def test_app_change_bumps_only_that_app_and_the_bundle(self):
        self.write("apps/snake/main.lua", "-- Snake\n-- version: 0.3\nprint(1)\n")
        self.commit()
        env, per_app = self.compute()
        self.assertEqual(env["FW_VERSION"], "261129001")  # firmware not rebuilt
        self.assertEqual(env["APPS_VERSION_NAME"], "0.1.261129002")
        self.assertEqual(env["SHIP"], "1")
        self.assertEqual(per_app["snake"], "0.3.261129002")
        self.assertEqual(per_app["hello"], "0.1.261129001")

    def test_firmware_change_bumps_only_firmware(self):
        self.write("firmware/src/main.cpp", "int y;\n")
        self.commit()
        env, _ = self.compute(today=261130)
        self.assertEqual(env["FW_VERSION_NAME"], "0.2.261130001")
        self.assertEqual(env["APPS_VERSION"], "261129001")
        self.assertEqual(env["SHIP"], "1")

    def test_minor_bump_in_version_file_bumps_firmware(self):
        self.write("VERSION", "fw=0.3\napps=0.1\nlauncher=0.1\n")
        self.commit()
        env, _ = self.compute()
        self.assertEqual(env["FW_VERSION_NAME"], "0.3.261129002")

    def test_files_outside_fw_and_apps_do_not_ship(self):
        self.write("CLAUDE.md", "notes\n")
        self.write("tests/test_x.py", "pass\n")
        self.commit()
        env, _ = self.compute()
        self.assertEqual(env["SHIP"], "0")

    def test_launcher_change_bumps_only_launcher(self):
        self.write("launcher/sakura/x.cpp", "int y;\n")
        self.commit()
        env, _ = self.compute()
        self.assertEqual(env["LAUNCHER_VERSION_NAME"], "0.1.261129002")
        self.assertEqual(env["FW_VERSION"], "261129001")
        self.assertEqual(env["APPS_VERSION"], "261129001")
        self.assertEqual(env["SHIP"], "1")

    def test_first_launcher_version_ships(self):
        del self.prev["launcher"], self.prev["launcher_name"]  # release from before launcher=
        env, _ = self.compute()
        # Each part counts its own builds, so this is the launcher's first today.
        self.assertEqual(env["LAUNCHER_VERSION_NAME"], "0.1.261129001")
        self.assertEqual(env["SHIP"], "1")

    def test_missing_launcher_line_in_version_file_fails(self):
        self.write("VERSION", "fw=0.2\napps=0.1\n")
        with self.assertRaises(SystemExit):
            self.compute()

    def test_build_codes_only_go_up(self):
        self.write("firmware/src/main.cpp", "int z;\n")
        self.commit()
        env, _ = self.compute(today=261128)  # clock behind the last release
        self.assertGreater(int(env["FW_VERSION"]), 261129001)


if __name__ == "__main__":
    unittest.main()
