// The list of saved Wi-Fi networks and its file format. PROTECTED: see CLAUDE.md.
//
// Kept on the SD card as /files_sakura/configs/wifi.json (ADR 0018), so it
// survives a reflash and can be edited on a computer:
//
//   {
//     "networks": [
//       {"ssid": "Home", "password": "secret"},
//       {"ssid": "Phone", "password": "hotspot"}
//     ]
//   }
//
// Plain C++ (no Arduino), so tests/test_wifi_list.py runs it on the host.
// The parser accepts any valid JSON with that shape: other keys and values
// are skipped, so a hand-edited file with extra fields still loads.
#pragma once
#include <stdint.h>

#include <string>
#include <vector>

namespace wifi_list {

struct Network {
    std::string ssid;
    std::string pass;
};

namespace detail {

struct Parser {
    const std::string &s;
    size_t i = 0;
    explicit Parser(const std::string &text) : s(text) {}

    void ws() {
        while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) i++;
    }
    bool eat(char c) {
        ws();
        if (i < s.size() && s[i] == c) {
            i++;
            return true;
        }
        return false;
    }
    static void utf8(std::string &out, uint32_t cp) {
        if (cp < 0x80) {
            out += (char)cp;
        } else if (cp < 0x800) {
            out += (char)(0xC0 | (cp >> 6));
            out += (char)(0x80 | (cp & 0x3F));
        } else if (cp < 0x10000) {
            out += (char)(0xE0 | (cp >> 12));
            out += (char)(0x80 | ((cp >> 6) & 0x3F));
            out += (char)(0x80 | (cp & 0x3F));
        } else {
            out += (char)(0xF0 | (cp >> 18));
            out += (char)(0x80 | ((cp >> 12) & 0x3F));
            out += (char)(0x80 | ((cp >> 6) & 0x3F));
            out += (char)(0x80 | (cp & 0x3F));
        }
    }
    bool hex4(uint32_t &v) {
        if (i + 4 > s.size()) return false;
        v = 0;
        for (int k = 0; k < 4; k++) {
            char c = s[i++];
            v <<= 4;
            if (c >= '0' && c <= '9') v |= c - '0';
            else if (c >= 'a' && c <= 'f') v |= c - 'a' + 10;
            else if (c >= 'A' && c <= 'F') v |= c - 'A' + 10;
            else return false;
        }
        return true;
    }
    bool str(std::string &out) {
        if (!eat('"')) return false;
        out.clear();
        while (i < s.size()) {
            char c = s[i++];
            if (c == '"') return true;
            if ((unsigned char)c < 0x20) return false;
            if (c != '\\') {
                out += c;
                continue;
            }
            if (i >= s.size()) return false;
            char e = s[i++];
            switch (e) {
                case '"': out += '"'; break;
                case '\\': out += '\\'; break;
                case '/': out += '/'; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'n': out += '\n'; break;
                case 'r': out += '\r'; break;
                case 't': out += '\t'; break;
                case 'u': {
                    uint32_t cp;
                    if (!hex4(cp)) return false;
                    if (cp >= 0xD800 && cp < 0xDC00) {  // surrogate pair
                        uint32_t lo;
                        if (i + 2 > s.size() || s[i] != '\\' || s[i + 1] != 'u') return false;
                        i += 2;
                        if (!hex4(lo) || lo < 0xDC00 || lo > 0xDFFF) return false;
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                    }
                    utf8(out, cp);
                    break;
                }
                default: return false;
            }
        }
        return false;
    }
    bool word(const char *w) {
        ws();
        size_t n = 0;
        while (w[n]) n++;
        if (s.compare(i, n, w) != 0) return false;
        i += n;
        return true;
    }
    // Skips any JSON value.
    bool skip(int depth = 0) {
        if (depth > 32) return false;
        ws();
        if (i >= s.size()) return false;
        char c = s[i];
        if (c == '"') {
            std::string t;
            return str(t);
        }
        if (c == '{') {
            i++;
            if (eat('}')) return true;
            do {
                std::string k;
                if (!str(k) || !eat(':') || !skip(depth + 1)) return false;
            } while (eat(','));
            return eat('}');
        }
        if (c == '[') {
            i++;
            if (eat(']')) return true;
            do {
                if (!skip(depth + 1)) return false;
            } while (eat(','));
            return eat(']');
        }
        if (word("true") || word("false") || word("null")) return true;
        size_t start = i;
        while (i < s.size() && (s[i] == '-' || s[i] == '+' || s[i] == '.' || s[i] == 'e' ||
                                s[i] == 'E' || (s[i] >= '0' && s[i] <= '9')))
            i++;
        return i > start;
    }
    bool network(Network &n) {
        if (!eat('{')) return false;
        n = Network();
        if (eat('}')) return true;
        do {
            std::string k;
            if (!str(k) || !eat(':')) return false;
            ws();
            if (k == "ssid" && i < s.size() && s[i] == '"') {
                if (!str(n.ssid)) return false;
            } else if (k == "password" && i < s.size() && s[i] == '"') {
                if (!str(n.pass)) return false;
            } else if (!skip()) {
                return false;
            }
        } while (eat(','));
        return eat('}');
    }
};

inline void quote(std::string &out, const std::string &v) {
    static const char *hex = "0123456789abcdef";
    out += '"';
    for (unsigned char c : v) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    out += "\\u00";
                    out += hex[c >> 4];
                    out += hex[c & 15];
                } else {
                    out += (char)c;
                }
        }
    }
    out += '"';
}

}  // namespace detail

// Reads the file's text into `out` (replacing it). Networks without an SSID
// are dropped; a repeated SSID keeps its first entry. Returns false, leaving
// `out` empty, if the text is not JSON of the shape above.
inline bool parse(const std::string &text, std::vector<Network> &out) {
    out.clear();
    detail::Parser p(text);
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
                        if (!p.network(n)) return false;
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
        detail::quote(out, list[k].ssid);
        out += ", \"password\": ";
        detail::quote(out, list[k].pass);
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
    if (list[k].pass == n.pass) return false;
    list[k].pass = n.pass;
    return true;
}

inline bool remove(std::vector<Network> &list, const std::string &ssid) {
    int k = find(list, ssid);
    if (k < 0) return false;
    list.erase(list.begin() + k);
    return true;
}

// Which saved network to join after a scan: the one with the strongest
// signal among those seen. `seen` and `rssi` are the scan results (same
// length). Returns an index into `list`, or -1 if none of them was seen.
inline int best(const std::vector<Network> &list, const std::vector<std::string> &seen,
                const std::vector<int> &rssi) {
    int pick = -1, pickRssi = -1000;
    for (size_t k = 0; k < seen.size() && k < rssi.size(); k++) {
        int idx = find(list, seen[k]);
        if (idx >= 0 && rssi[k] > pickRssi) {
            pick     = idx;
            pickRssi = rssi[k];
        }
    }
    return pick;
}

}  // namespace wifi_list
