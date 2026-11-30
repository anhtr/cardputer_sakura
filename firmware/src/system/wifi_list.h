// The list of saved Wi-Fi networks and its file format. PROTECTED: see CLAUDE.md.
//
// Kept on the SD card as /files_sakura/configs/wifi.json (ADR 0018), so it
// survives a reflash and can be edited on a computer:
//
//   {
//     "networks": [
//       {"ssid": "Home", "password": "secret"},
//       {"ssid": "Phone", "password_enc": "v1:..."}
//     ]
//   }
//
// "password_enc" is the password encrypted with the device passphrase
// (secrets.h, ADR 0019). A plain "password" typed on a computer is
// encrypted the next time the device saves the file.
//
// Plain C++ (no Arduino), so tests/test_wifi_list.py runs it on the host.
// The parser accepts any valid JSON with that shape: other keys and values
// are skipped, so a hand-edited file with extra fields still loads.
#pragma once
#include <stdint.h>

#include <string>
#include <vector>

#include "json_lite.h"

namespace wifi_list {

struct Network {
    std::string ssid;
    std::string pass;     // in plain text, once known
    std::string passEnc;  // "password_enc" as in the file (device passphrase, ADR 0019)
    bool locked = false;  // passEnc could not be read (wrong or no key): pass unknown
};

// One {"ssid": ..., "password": ..., "password_enc": ...} object.
inline bool readNetwork(json_lite::Parser &p, Network &n) {
    if (!p.eat('{')) return false;
    n = Network();
    if (p.eat('}')) return true;
    do {
        std::string k;
        if (!p.str(k) || !p.eat(':')) return false;
        p.ws();
        bool isStr = p.i < p.s.size() && p.s[p.i] == '"';
        if (k == "ssid" && isStr) {
            if (!p.str(n.ssid)) return false;
        } else if (k == "password" && isStr) {
            if (!p.str(n.pass)) return false;
        } else if (k == "password_enc" && isStr) {
            if (!p.str(n.passEnc)) return false;
        } else if (!p.skip()) {
            return false;
        }
    } while (p.eat(','));
    return p.eat('}');
}

// Reads the file's text into `out` (replacing it). Networks without an SSID
// are dropped; a repeated SSID keeps its first entry. Returns false, leaving
// `out` empty, if the text is not JSON of the shape above.
inline bool parse(const std::string &text, std::vector<Network> &out) {
    out.clear();
    json_lite::Parser p(text);
    std::vector<Network> found;
    if (!p.eat('{')) return false;
    if (!p.eat('}')) {
        do {
            std::string k;
            if (!p.str(k) || !p.eat(':')) return false;
            if (k == "networks") {
                if (!p.eat('[')) return false;
                if (!p.eat(']')) {
                    do {
                        Network n;
                        if (!readNetwork(p, n)) return false;
                        bool dup = false;
                        for (auto &f : found) dup = dup || f.ssid == n.ssid;
                        if (!n.ssid.empty() && !dup) found.push_back(n);
                    } while (p.eat(','));
                    if (!p.eat(']')) return false;
                }
            } else if (!p.skip()) {
                return false;
            }
        } while (p.eat(','));
        if (!p.eat('}')) return false;
    }
    p.ws();
    if (p.i != text.size()) return false;
    out = found;
    return true;
}

// The file's text: one network per line, so a person can read and edit it.
inline std::string serialize(const std::vector<Network> &list) {
    std::string out = "{\n  \"networks\": [";
    for (size_t k = 0; k < list.size(); k++) {
        out += k ? ",\n    {\"ssid\": " : "\n    {\"ssid\": ";
        json_lite::quote(out, list[k].ssid);
        // Encrypted if it has been (wifi_setup fills passEnc before saving
        // when a device passphrase is set), else plain.
        if (!list[k].passEnc.empty()) {
            out += ", \"password_enc\": ";
            json_lite::quote(out, list[k].passEnc);
        } else {
            out += ", \"password\": ";
            json_lite::quote(out, list[k].pass);
        }
        out += "}";
    }
    out += list.empty() ? "]\n}\n" : "\n  ]\n}\n";
    return out;
}

inline int find(const std::vector<Network> &list, const std::string &ssid) {
    for (size_t k = 0; k < list.size(); k++)
        if (list[k].ssid == ssid) return (int)k;
    return -1;
}

// Adds the network, or updates the password of the one with that SSID.
// Returns true if the list changed.
inline bool upsert(std::vector<Network> &list, const Network &n) {
    if (n.ssid.empty()) return false;
    int k = find(list, n.ssid);
    if (k < 0) {
        list.push_back(n);
        return true;
    }
    if (list[k].pass == n.pass && !list[k].locked) return false;
    list[k] = n;  // a newly typed password also unlocks a locked entry
    return true;
}

inline bool remove(std::vector<Network> &list, const std::string &ssid) {
    int k = find(list, ssid);
    if (k < 0) return false;
    list.erase(list.begin() + k);
    return true;
}

// Which saved network to join after a scan: the one with the strongest
// signal among those seen (locked ones, whose password is unknown, are
// skipped). `seen` and `rssi` are the scan results (same length). Returns an
// index into `list`, or -1 if none of them was seen.
inline int best(const std::vector<Network> &list, const std::vector<std::string> &seen,
                const std::vector<int> &rssi) {
    int pick = -1, pickRssi = -1000;
    for (size_t k = 0; k < seen.size() && k < rssi.size(); k++) {
        int idx = find(list, seen[k]);
        if (idx >= 0 && !list[idx].locked && rssi[k] > pickRssi) {
            pick     = idx;
            pickRssi = rssi[k];
        }
    }
    return pick;
}

}  // namespace wifi_list
