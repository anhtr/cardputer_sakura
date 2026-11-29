"""The launcher and Sakura must agree on NVS keys and SD file names.

launcher/sakura/sakura_handoff.cpp (launcher side) and
firmware/src/system/launcher_link.cpp (Sakura side) each spell them out; this
checks the shared ones match. The contract is documented in launcher/README.md.
"""
import os
import re
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
LAUNCHER = os.path.join(ROOT, "launcher", "sakura", "sakura_handoff.cpp")
GUEST = os.path.join(ROOT, "firmware", "src", "system", "launcher_link.cpp")
README = os.path.join(ROOT, "launcher", "README.md")

# key -> NVS type, as listed in launcher/README.md
KEYS = {
    "label": "str", "pend": "u32", "inst": "u32", "ok": "u32",
    "tries": "u8", "fail": "u8", "bad": "u32", "rb": "u8",
}
# Upstream M5Launcher's own settings (namespace "launcher"), read by Sakura.
# The bootloader reads DDLB as a u8.
LAUNCHER_SETTINGS = {"DDLB": "u8"}


def read(path):
    with open(path) as f:
        return f.read()


def constants(src):
    """kName = "value" string constants."""
    return dict(re.findall(r'constexpr const char \*(k\w+)\s*=\s*"([^"]*)"', src))


def nvs_keys(src):
    """Key -> set of types used, from raw NVS calls and Preferences calls."""
    found = {}
    for typ, key in re.findall(r'nvs_[gs]et_(u8|u32|str)\(h, "(\w+)"', src):
        found.setdefault(key, set()).add(typ)
    pref = {"UInt": "u32", "UChar": "u8", "String": "str"}
    for typ, key in re.findall(r'\.(?:get|put)(UInt|UChar|String)\("(\w+)"', src):
        found.setdefault(key, set()).add(pref[typ])
    for key in re.findall(r'\.remove\("(\w+)"', src):
        found.setdefault(key, set())
    return found


class LauncherContract(unittest.TestCase):
    def setUp(self):
        self.launcher = read(LAUNCHER)
        self.guest = read(GUEST)

    def test_same_namespace_and_files(self):
        a, b = constants(self.launcher), constants(self.guest)
        for name in ["kNs", "kUpdateBin", "kUpdateTxt", "kCurrentBin",
                     "kCurrentTxt", "kGoodBin", "kGoodTxt"]:
            self.assertIn(name, a, "launcher side lacks " + name)
            self.assertIn(name, b, "Sakura side lacks " + name)
            self.assertEqual(a[name], b[name], name)
        self.assertEqual(a["kNs"], "sakura")

    def test_keys_known_and_typed_alike(self):
        for side, src in [("launcher", self.launcher), ("Sakura", self.guest)]:
            known = dict(KEYS, **LAUNCHER_SETTINGS)
            for key, types in nvs_keys(src).items():
                self.assertIn(key, known, "%s uses undocumented NVS key %r" % (side, key))
                for t in types:
                    self.assertEqual(t, known[key], "%s: %r used as %s" % (side, key, t))

    def test_readme_lists_every_key(self):
        readme = read(README)
        for key in KEYS:
            self.assertIn("| `%s` |" % key, readme, key)

    def test_meta_fields_match(self):
        # Sakura writes update.txt, the launcher reads it.
        written = re.search(r'printf\("(build=[^"]*)"', self.guest).group(1)
        for field in ["build", "name", "size", "sha256"]:
            self.assertIn(field + "=", written)
            self.assertIn('k == "%s"' % field, self.launcher)


if __name__ == "__main__":
    unittest.main()
