"""Tests for firmware/src/app/file_sync_logic.h: file sync to a GitHub repo
(ADR 0025). The sync.json format, the uploaded copies of settings files (no
plain secrets), git blob IDs, the upload record, and what is done with each
file (upload, leave, or upload under a conflict name).

Compiles a small host program with the system C++ compiler, so it runs
without a device. Skipped if no compiler is installed.
"""
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SRC = os.path.join(ROOT, "firmware", "src")
CXX = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")

# Commands on stdin, one per line, fields separated by TAB; \n in a field is
# written as \\n. Answers on stdout, one line each (newlines as \\n).
PROGRAM = r"""
#include <iostream>
#include "app/file_sync_logic.h"
using namespace file_sync_logic;
static std::string unesc(const std::string &s) {
    std::string o;
    for (size_t i = 0; i < s.size(); i++) {
        if (s[i] == '\\' && i + 1 < s.size() && s[i + 1] == 'n') { o += '\n'; i++; }
        else o += s[i];
    }
    return o;
}
static std::string esc(const std::string &s) {
    std::string o;
    for (char c : s) { if (c == '\n') o += "\\n"; else o += c; }
    return o;
}
static void shaHex(const std::string &h, uint8_t out[8]) { unhex(h, out, 8); }
int main() {
    std::string line;
    while (std::getline(std::cin, line)) {
        std::vector<std::string> f; std::string cur;
        for (char c : line) { if (c == '\t') { f.push_back(unesc(cur)); cur.clear(); } else cur += c; }
        f.push_back(unesc(cur));
        const std::string &cmd = f[0];
        if (cmd == "blob") {
            std::cout << blobId(f[1]) << "\n";
        } else if (cmd == "config") {
            Config c;
            bool ok = parseConfig(f[1], c);
            std::cout << (ok ? "ok" : "bad") << "\t" << c.repo << "\t" << c.repoEnc << "\t" << c.token
                      << "\t" << c.tokenEnc << "\t" << c.branch << "\t" << c.folder << "\t" << c.autoSync
                      << "\t" << c.intervalMin << "\n";
        } else if (cmd == "configroundtrip") {
            Config c; parseConfig(f[1], c);
            std::cout << esc(serializeConfig(c)) << "\n";
        } else if (cmd == "redactsync") {
            std::string out;
            std::cout << (redactSyncJson(f[1], out) ? esc(out) : std::string("bad")) << "\n";
        } else if (cmd == "redactwifi") {
            std::string out;
            std::cout << (redactWifiJson(f[1], out) ? esc(out) : std::string("bad")) << "\n";
        } else if (cmd == "uploaded") {
            std::string names;
            for (auto &c : uploadedConfigs()) names += (names.empty() ? "" : ",") + std::string(c.name);
            std::cout << names << "\n";
        } else if (cmd == "applist") {
            std::string out;
            std::cout << (copyAppList(f[1], out) ? esc(out) : std::string("bad")) << "\n";
        } else if (cmd == "device") {
            uint8_t mac[6] = {0x10, 0x20, 0x30, 0xa1, 0xb2, 0xc3};
            std::cout << deviceName(mac) << "\n";
        } else if (cmd == "repo") {
            std::cout << validRepo(f[1]) << "\n";
        } else if (cmd == "branch") {
            std::cout << validBranch(f[1]) << "\n";
        } else if (cmd == "folder") {
            std::string out;
            bool ok = cleanFolder(f[1], out);
            std::cout << ok << "\t" << out << "\n";
        } else if (cmd == "url") {
            std::cout << urlEncodePath(f[1]) << "\n";
        } else if (cmd == "appendonly") {
            std::cout << isAppendOnly(f[1], f[2]) << "\n";
        } else if (cmd == "skip") {
            std::cout << skipName(f[1]) << "\n";
        } else if (cmd == "cut") {
            // cut <file content> <tail length>
            const std::string &s = f[1];
            uint32_t n = std::stoul(f[2]);
            if (n > s.size()) n = s.size();
            std::cout << cutLength(s.size(), s.data() + s.size() - n, n) << "\n";
        } else if (cmd == "conflict") {
            // conflict <name> <taken,taken,...>
            std::vector<std::string> taken; std::string t;
            for (char c : f[2] + ",") { if (c == ',') { if (!t.empty()) taken.push_back(t); t.clear(); } else t += c; }
            std::cout << conflictName(f[1], [&](const std::string &x) {
                for (auto &y : taken) if (y == x) return true;
                return false;
            }) << "\n";
        } else if (cmd == "snap") {
            std::cout << snapshotDir(std::stoul(f[1]), std::stoll(f[2])) << "\n";
        } else if (cmd == "record") {
            std::string line = recordLine(f[1], std::stoul(f[2]), std::stoul(f[3]), std::stoul(f[4]), f[5], f[6]);
            std::string name, remote; Entry e;
            bool ok = parseRecordLine(line.substr(0, line.size() - 1), name, e, remote);
            std::cout << esc(line) << "\t" << ok << "\t" << name << "\t" << e.seenSize << "\t" << e.mtime
                      << "\t" << e.upLen << "\t" << hex(e.sha, 8) << "\t" << remote << "\t"
                      << (e.name == fnv64(f[1])) << "\n";
        } else if (cmd == "parserecord") {
            std::string name, remote; Entry e;
            std::cout << parseRecordLine(f[1], name, e, remote) << "\n";
        } else if (cmd == "decide") {
            // decide <rec: -|upLen:sha> <remote: -|size:sha> <appendOnly> <len> <full sha> <prefixOk>
            Entry e; Remote r; const Entry *rec = nullptr;
            if (f[1] != "-") { size_t c = f[1].find(':'); e.upLen = std::stoul(f[1].substr(0, c)); shaHex(f[1].substr(c + 1), e.sha); rec = &e; }
            if (f[2] != "-") { size_t c = f[2].find(':'); r.exists = true; r.size = std::stoul(f[2].substr(0, c)); shaHex(f[2].substr(c + 1), r.sha); }
            uint8_t full[8]; shaHex(f[5], full);
            Action a = decide(rec, r, f[3] == "1", std::stoul(f[4]), full, f[6] == "1");
            std::cout << (a == Action::Same ? "same" : a == Action::Upload ? "upload" : "conflict")
                      << "\t" << prefixToCheck(rec, r, f[3] == "1") << "\n";
        } else if (cmd == "needshash") {
            Entry e;
            if (f[1] != "-") { e.seenSize = std::stoul(f[1]); e.mtime = std::stoul(f[2]); }
            std::cout << needsHash(f[1] == "-" ? nullptr : &e, std::stoul(f[3]), std::stoul(f[4])) << "\n";
        } else if (cmd == "battery") {
            std::cout << batteryAllowsAuto(f[1] == "1", f[2] == "1", f[3] == "1") << "\n";
        } else if (cmd == "jsonget") {
            std::string out;
            bool ok = f.size() == 4 ? jsonString(f[1], {f[2].c_str(), f[3].c_str()}, out)
                                    : jsonString(f[1], {f[2].c_str()}, out);
            std::cout << (ok ? out : std::string("<none>")) << "\n";
        } else if (cmd == "tree") {
            std::vector<TreeItem> items;
            for (size_t k = 2; k + 1 < f.size(); k += 2) items.push_back({f[k], f[k + 1], 0});
            std::cout << treeBody(f[1], items) << "\n";
        } else if (cmd == "commit") {
            std::cout << commitBody(f[1], f[2], f[3]) << "\t" << refBody(f[2]) << "\n";
        } else if (cmd == "scan") {
            TreeScanner s; std::string out;
            s.onItem = [&](const TreeItem &it) { out += it.path + "=" + std::to_string(it.size) + ":" + it.sha.substr(0, 7) + ";"; };
            for (char c : f[1]) s.feed(c);
            std::cout << out << "\t" << s.truncated << "\n";
        } else {
            std::cout << "usage\n";
        }
    }
}
"""


def git_blob(data: bytes) -> str:
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


@unittest.skipIf(CXX is None, "no C++ compiler")
class FileSyncLogicTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        src = os.path.join(cls.tmp, "t.cpp")
        cls.exe = os.path.join(cls.tmp, "t")
        with open(src, "w") as f:
            f.write(PROGRAM)
        subprocess.run([CXX, "-std=c++17", "-Wall", "-Werror", "-I", SRC, src, "-o", cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def ask(self, *fields):
        line = "\t".join(str(x).replace("\n", "\\n") for x in fields) + "\n"
        out = subprocess.run([self.exe], input=line, capture_output=True, text=True, check=True).stdout
        return out.rstrip("\n").replace("\\n", "\n")

    # --- git blob IDs ---------------------------------------------------

    def test_blob_ids_match_git(self):
        for text in ["", "a", "hello\n", "x" * 55, "y" * 56, "z" * 64, "boot,uptime\n" * 300]:
            self.assertEqual(self.ask("blob", text), git_blob(text.encode()), repr(text[:20]))

    # --- sync.json --------------------------------------------------------

    def test_config_defaults_and_fields(self):
        got = self.ask("config", "{}").split("\t")
        self.assertEqual(got, ["ok", "", "", "", "", "main", "", "0", "60"])
        text = json.dumps({"repo": "me/data", "token_enc": "v1:abc", "branch": "logs",
                           "folder": "cardputer", "auto": True, "interval_min": 120, "extra": [1, {"a": 2}]})
        got = self.ask("config", text).split("\t")
        self.assertEqual(got, ["ok", "me/data", "", "", "v1:abc", "logs", "cardputer", "1", "120"])

    def test_config_interval_is_clamped(self):
        self.assertEqual(self.ask("config", '{"interval_min": 1}').split("\t")[-1], "15")
        self.assertEqual(self.ask("config", '{"interval_min": 99999}').split("\t")[-1], "1440")
        self.assertEqual(self.ask("config", '{"interval_min": 99999999999}').split("\t")[0], "bad")
        self.assertEqual(self.ask("config", '{"interval_min": 30.5}').split("\t")[0], "bad")

    def test_config_rejects_bad_json(self):
        for bad in ["", "[]", "{", '{"repo": }', '{"auto": tru}', "{} x"]:
            self.assertTrue(self.ask("config", bad).startswith("bad"), bad)

    def test_config_roundtrip_keeps_plain_until_encrypted(self):
        out = json.loads(self.ask("configroundtrip", '{"repo": "me/data", "token": "ghp_x"}'))
        self.assertEqual(out["repo"], "me/data")
        self.assertEqual(out["token"], "ghp_x")
        out = json.loads(self.ask("configroundtrip", '{"repo_enc": "v1:r", "token_enc": "v1:t"}'))
        self.assertEqual(out["repo_enc"], "v1:r")
        self.assertNotIn("repo", out)
        self.assertNotIn("token", out)

    # --- uploaded copies: encrypted secrets only ------------------------

    def test_sync_json_copy_drops_plain_secrets(self):
        text = json.dumps({"repo": "me/data", "token": "ghp_secret", "folder": "f"})
        out = self.ask("redactsync", text)
        self.assertNotIn("me/data", out)
        self.assertNotIn("ghp_secret", out)
        self.assertEqual(json.loads(out)["folder"], "f")

    def test_sync_json_copy_keeps_encrypted_secrets(self):
        out = json.loads(self.ask("redactsync", json.dumps({"repo_enc": "v1:R", "token_enc": "v1:T"})))
        self.assertEqual(out["repo_enc"], "v1:R")
        self.assertEqual(out["token_enc"], "v1:T")

    def test_wifi_json_copy_keeps_names_and_encrypted_passwords_only(self):
        text = json.dumps({"networks": [
            {"ssid": "Home", "password": "plain-secret"},
            {"ssid": "Phone", "password_enc": "v1:enc"},
            {"ssid": "Both", "password": "also-plain", "password_enc": "v1:x"},
        ]})
        out = self.ask("redactwifi", text)
        self.assertNotIn("plain-secret", out)
        self.assertNotIn("also-plain", out)
        nets = json.loads(out)["networks"]
        self.assertEqual(nets[0], {"ssid": "Home"})
        self.assertEqual(nets[1], {"ssid": "Phone", "password_enc": "v1:enc"})
        # A plain password next to an encrypted one wins on the device (it is
        # re-encrypted on the next save), so the old encrypted one is not sent.
        self.assertEqual(nets[2], {"ssid": "Both"})

    def test_unparseable_configs_are_not_uploaded(self):
        self.assertEqual(self.ask("redactwifi", '{"networks": [}'), "bad")
        self.assertEqual(self.ask("redactsync", "not json"), "bad")

    def test_app_lists_keep_only_folder_names(self):
        self.assertEqual(self.ask("applist", "notes\nsnake \n\nbad/../x\nled_2\n"),
                         "notes\nsnake\nled_2\n")
        self.assertEqual(self.ask("applist", ""), "")

    def test_app_lists_are_uploaded(self):
        self.assertEqual(self.ask("uploaded"), "wifi.json,sync.json,favorites.txt,recent.txt")

    # --- names and paths ------------------------------------------------

    def test_device_name_from_mac(self):
        self.assertEqual(self.ask("device"), "cp-a1b2c3")

    def test_repo_and_branch_names(self):
        for good in ["me/data", "a-b/c_d.e"]:
            self.assertEqual(self.ask("repo", good), "1", good)
        for bad in ["", "me", "/data", "me/", "me/da/ta", "me/da ta", "me/da?ta"]:
            self.assertEqual(self.ask("repo", bad), "0", bad)
        self.assertEqual(self.ask("branch", "main"), "1")
        self.assertEqual(self.ask("branch", "sync/dev"), "1")
        for bad in ["", "/x", "x/", "a..b", "a b"]:
            self.assertEqual(self.ask("branch", bad), "0", bad)

    def test_folder_is_cleaned(self):
        self.assertEqual(self.ask("folder", "/a//b/"), "1\ta/b")
        self.assertEqual(self.ask("folder", ""), "1\t")
        self.assertEqual(self.ask("folder", "my data/x"), "1\tmy data/x")
        for bad in ["a/../b", "./a", "a?b", "a\\b"]:
            self.assertEqual(self.ask("folder", bad).split("\t")[0], "0", bad)

    def test_url_encoding(self):
        self.assertEqual(self.ask("url", "cp-a1/logs/x y.csv"), "cp-a1/logs/x%20y.csv")
        self.assertEqual(self.ask("url", "a:b#c"), "a%3Ab%23c")

    def test_append_only_files(self):
        self.assertEqual(self.ask("appendonly", "logs/device", "log_device_00042.csv"), "1")
        self.assertEqual(self.ask("appendonly", "logs", "x.csv"), "1")
        self.assertEqual(self.ask("appendonly", "logs", "boot_count.txt"), "0")
        self.assertEqual(self.ask("appendonly", "apps/snake", "scores.csv"), "0")
        self.assertEqual(self.ask("appendonly", "logsx", "a.csv"), "0")

    def test_skipped_names(self):
        self.assertEqual(self.ask("skip", "wifi.json.tmp"), "1")
        self.assertEqual(self.ask("skip", ".hidden"), "1")
        self.assertEqual(self.ask("skip", "log.csv"), "0")

    def test_line_cut(self):
        self.assertEqual(self.ask("cut", "a,b\nc,d\npart", 512), str(len("a,b\nc,d\n")))
        self.assertEqual(self.ask("cut", "a,b\nc,d\n", 512), str(len("a,b\nc,d\n")))
        self.assertEqual(self.ask("cut", "no newline", 512), str(len("no newline")))
        # Only the tail is looked at.
        self.assertEqual(self.ask("cut", "a\n" + "x" * 20, 10), str(22))

    def test_conflict_names(self):
        self.assertEqual(self.ask("conflict", "log_00042.csv", ""), "log_00042_conflict_1.csv")
        self.assertEqual(self.ask("conflict", "log_00042.csv", "log_00042_conflict_1.csv"),
                         "log_00042_conflict_2.csv")
        self.assertEqual(self.ask("conflict", "README", ""), "README_conflict_1")
        self.assertEqual(self.ask("conflict", ".x", ""), ".x_conflict_1")

    def test_snapshot_folder(self):
        self.assertEqual(self.ask("snap", 42, 0), "00042_nodate")
        self.assertEqual(self.ask("snap", 7, 1764602096), "00007_2025-12-01T151456Z")
        self.assertEqual(self.ask("snap", 123456, 951782400), "123456_2000-02-29T000000Z")

    # --- the record -----------------------------------------------------

    def test_record_line_roundtrip(self):
        sha = git_blob(b"x")
        got = self.ask("record", "log.csv", 100, 1700000000, 90, sha, "").split("\t")
        self.assertEqual(got[0], f"log.csv\t100\t1700000000\t90\t{sha}\n".split("\t")[0])
        self.assertEqual(got[-8:], ["1", "log.csv", "100", "1700000000", "90", sha[:16], "", "1"])
        got = self.ask("record", "log.csv", 5, 0, 5, sha, "log_conflict_1.csv").split("\t")
        self.assertEqual(got[-2], "log_conflict_1.csv")

    def test_bad_record_lines_are_ignored(self):
        sha = git_blob(b"x")
        for bad in ["", "# logs/device", "name\t1\t2\t3", f"name\tx\t2\t3\t{sha}", f"\t1\t2\t3\t{sha}",
                    "name\t1\t2\t3\tshort"]:
            self.assertEqual(self.ask("parserecord", bad), "0", bad)

    # --- decisions ------------------------------------------------------

    def test_needs_hash(self):
        self.assertEqual(self.ask("needshash", "-", 0, 5000, 7), "1")      # no record
        self.assertEqual(self.ask("needshash", 5000, 7, 5000, 7), "0")     # unchanged, not small
        self.assertEqual(self.ask("needshash", 5000, 7, 5001, 7), "1")     # grew
        self.assertEqual(self.ask("needshash", 5000, 7, 5000, 8), "1")     # touched
        self.assertEqual(self.ask("needshash", 100, 7, 100, 7), "1")       # small: always checked

    A = "a" * 16
    B = "b" * 16
    C = "c" * 16

    def test_new_file_uploads(self):
        self.assertEqual(self.ask("decide", "-", "-", 1, 10, self.A, 1), "upload\t0")

    def test_same_content_is_noted_only(self):
        self.assertEqual(self.ask("decide", f"10:{self.A}", "-", 1, 10, self.A, 1), "same\t10")
        self.assertEqual(self.ask("decide", "-", f"10:{self.A}", 1, 10, self.A, 1), "same\t10")

    def test_grown_log_uploads_when_start_is_unchanged(self):
        self.assertEqual(self.ask("decide", f"10:{self.A}", "-", 1, 20, self.B, 1), "upload\t10")

    def test_changed_log_is_a_conflict(self):
        # The part already uploaded changed.
        self.assertEqual(self.ask("decide", f"10:{self.A}", "-", 1, 20, self.B, 0), "conflict\t10")
        # Shrank.
        self.assertEqual(self.ask("decide", f"10:{self.A}", "-", 1, 5, self.B, 1), "conflict\t10")

    def test_lost_record_checks_the_repo_copy(self):
        self.assertEqual(self.ask("decide", "-", f"10:{self.A}", 1, 20, self.B, 1), "upload\t10")
        self.assertEqual(self.ask("decide", "-", f"10:{self.A}", 1, 20, self.B, 0), "conflict\t10")

    def test_files_rewritten_in_place_are_replaced(self):
        self.assertEqual(self.ask("decide", f"10:{self.A}", "-", 0, 4, self.C, 0), "upload\t0")
        self.assertEqual(self.ask("decide", "-", f"10:{self.A}", 0, 4, self.C, 0), "upload\t0")

    def test_battery_rule_for_automatic_sync(self):
        self.assertEqual(self.ask("battery", 1, 0, 0), "1")  # above 50%
        self.assertEqual(self.ask("battery", 0, 1, 0), "1")  # charging
        self.assertEqual(self.ask("battery", 0, 0, 1), "1")  # battery off, on USB
        self.assertEqual(self.ask("battery", 0, 0, 0), "0")  # Mid or Low

    # --- GitHub JSON ----------------------------------------------------

    def test_json_get(self):
        ref = '{"ref":"refs/heads/main","object":{"type":"commit","sha":"abc","url":"u"}}'
        self.assertEqual(self.ask("jsonget", ref, "object", "sha"), "abc")
        self.assertEqual(self.ask("jsonget", '{"x":[1,{"sha":"no"}],"sha":"yes"}', "sha"), "yes")
        self.assertEqual(self.ask("jsonget", '{"x":1}', "sha"), "<none>")

    def test_request_bodies(self):
        body = json.loads(self.ask("tree", "base", "d/cp-1/a b.csv", "s1", "d/cp-1/x", "s2"))
        self.assertEqual(body["base_tree"], "base")
        self.assertEqual(body["tree"], [
            {"path": "d/cp-1/a b.csv", "mode": "100644", "type": "blob", "sha": "s1"},
            {"path": "d/cp-1/x", "mode": "100644", "type": "blob", "sha": "s2"},
        ])
        commit, ref = self.ask("commit", 'Sync "cp-1"', "tree1", "parent1").split("\t")
        self.assertEqual(json.loads(commit), {"message": 'Sync "cp-1"', "tree": "tree1", "parents": ["parent1"]})
        self.assertEqual(json.loads(ref), {"sha": "tree1", "force": False})

    def test_tree_scanner(self):
        sha1, sha2 = git_blob(b"1"), git_blob(b"2")
        listing = json.dumps({
            "sha": "root", "url": "u",
            "tree": [
                {"path": "log_{1}.csv", "mode": "100644", "type": "blob", "sha": sha1, "size": 12, "url": "x"},
                {"path": "sub", "mode": "040000", "type": "tree", "sha": sha2, "url": "y"},
                {"path": 'we"ird]', "mode": "100644", "type": "blob", "sha": sha2, "size": 0, "url": "z"},
            ],
            "truncated": False,
        }, indent=1)
        items, truncated = self.ask("scan", listing.replace("\n", " ")).split("\t")
        self.assertEqual(items, f"log_{{1}}.csv=12:{sha1[:7]};we\"ird]=0:{sha2[:7]};")
        self.assertEqual(truncated, "0")
        # Sizes of 1,000,000 bytes and more (up to 4 GB) are read too.
        big = json.dumps({"tree": [
            {"path": "big.csv", "type": "blob", "sha": sha1, "size": 1234567},
            {"path": "huge.bin", "type": "blob", "sha": sha2, "size": 4294967295},
            {"path": "next.csv", "type": "blob", "sha": sha1, "size": 3},
        ]})
        items, _ = self.ask("scan", big).split("\t")
        self.assertEqual(items, f"big.csv=1234567:{sha1[:7]};huge.bin=4294967295:{sha2[:7]};next.csv=3:{sha1[:7]};")
        _, truncated = self.ask("scan", '{"tree":[],"truncated":true}').split("\t")
        self.assertEqual(truncated, "1")


if __name__ == "__main__":
    unittest.main()
