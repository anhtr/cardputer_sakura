// Home screen logic (ADR 0029): the tile grid's moves, the Alt + letter keys,
// search matching and the recent apps list. Plain C++ with no Arduino calls,
// so tests/test_home_logic.py runs it on a computer; drawing and keys are in
// app.cpp.
#pragma once
#include <ctype.h>

#include <string>
#include <vector>

namespace home {

constexpr int kCols       = 3;  // the grid always has 3 columns; rows grow
constexpr size_t kRecents = 2;  // recent apps shown above the favorites

enum class Dir { Up, Down, Left, Right };

inline int rowsFor(int n) { return (n + kCols - 1) / kCols; }

// The tile selected after one move in a grid of n tiles, filled row by row
// (the last row may be short, its tiles on the left). Left and right step
// through every tile in order and wrap around; up and down stay in the
// column and wrap within it.
inline int move(int sel, int n, Dir d) {
    if (n <= 0) return 0;
    if (d == Dir::Left) return (sel + n - 1) % n;
    if (d == Dir::Right) return (sel + 1) % n;
    int col = sel % kCols;
    int rowsInCol = (n - col + kCols - 1) / kCols;  // tiles in this column
    if (rowsInCol <= 0) return sel;
    int row = sel / kCols;
    row = d == Dir::Down ? (row + 1) % rowsInCol : (row + rowsInCol - 1) % rowsInCol;
    return row * kCols + col;
}

// One key per tile for Alt + letter: the first letter or digit of its title
// that no earlier tile took, as a lowercase character, or 0 if none is left.
inline std::vector<char> hotkeys(const std::vector<std::string> &titles) {
    std::vector<char> keys;
    std::string taken;
    for (const auto &t : titles) {
        char k = 0;
        for (char c : t) {
            char l = (char)tolower((unsigned char)c);
            if (!isalnum((unsigned char)l)) continue;
            if (taken.find(l) == std::string::npos) {
                k = l;
                break;
            }
        }
        if (k) taken += k;
        keys.push_back(k);
    }
    return keys;
}

// Keys that type into the search: letters and digits, and a space once
// something is typed. The navigation keys (; . , /) are not in here.
inline bool startsSearch(char c) { return isalnum((unsigned char)c) != 0; }
inline bool typesInSearch(char c, size_t queryLen) {
    return startsSearch(c) || (c == ' ' && queryLen > 0);
}

// The keys that went down since the last keyboard reading. The Cardputer
// reports every printable key held down (in key-position order, not press
// order), so with overlapping presses (a down, b down, a up) taking the first
// held key would type "aab". Each key counts once, ignoring case (Shift held
// later does not make it new).
inline std::vector<char> newlyPressed(const std::vector<char> &before,
                                      const std::vector<char> &now) {
    std::vector<char> left = before, out;
    for (char c : now) {
        bool held = false;
        for (size_t i = 0; i < left.size(); i++) {
            if (tolower((unsigned char)left[i]) == tolower((unsigned char)c)) {
                left.erase(left.begin() + i);
                held = true;
                break;
            }
        }
        if (!held) out.push_back(c);
    }
    return out;
}

// Whether an app title matches the typed text: anywhere, ignoring case.
inline bool matches(const std::string &title, const std::string &query) {
    if (query.empty()) return true;
    if (query.size() > title.size()) return false;
    for (size_t i = 0; i + query.size() <= title.size(); i++) {
        size_t j = 0;
        while (j < query.size() &&
               tolower((unsigned char)title[i + j]) == tolower((unsigned char)query[j]))
            j++;
        if (j == query.size()) return true;
    }
    return false;
}

// Puts an app at the front of the recent list, without duplicates, keeping
// at most `max` entries.
inline void pushRecent(std::vector<std::string> &list, const std::string &folder,
                       size_t max = kRecents) {
    for (size_t i = 0; i < list.size(); i++) {
        if (list[i] == folder) {
            list.erase(list.begin() + i);
            break;
        }
    }
    list.insert(list.begin(), folder);
    if (list.size() > max) list.resize(max);
}

// Adds the app to the favorites, or removes it if it is there. Returns true
// if it is a favorite afterwards.
inline bool toggle(std::vector<std::string> &list, const std::string &folder) {
    for (size_t i = 0; i < list.size(); i++) {
        if (list[i] == folder) {
            list.erase(list.begin() + i);
            return false;
        }
    }
    list.push_back(folder);
    return true;
}

}  // namespace home
