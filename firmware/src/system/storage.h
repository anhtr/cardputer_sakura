// microSD card. PROTECTED: see CLAUDE.md.
// The card is mounted at /sd, so plain C/Lua file paths look like "/sd/apps/x".
#pragma once
#include <string>

namespace storage {

constexpr const char *kMount   = "/sd";
constexpr const char *kAppsDir = "/sd/apps";  // as a C path
constexpr const char *kAppsRel = "/apps";     // as an Arduino SD path

bool mount();     // safe to call again; retries if no card was found before
bool mounted();

// Creates every folder in an Arduino SD path like "/apps/snake/data".
bool makeDirs(const char *sdPath);

// Settings files (Arduino SD paths), kept safe across power cuts:
// writeText writes "<path>.tmp", then swaps it in (making the folder if
// needed). If a cut left only "<path>.tmp", it is moved into place first
// (by readText or writeText), never overwritten.
bool writeText(const char *sdPath, const std::string &text);

enum class ReadResult {
    Ok,       // `out` holds the file
    Missing,  // no such file (and no card counts as missing)
    Error,    // the file is there but could not be read: do not overwrite it
};
ReadResult readText(const char *sdPath, std::string &out);

// Removes the file and any leftover "<path>.tmp". False if one stays.
bool removeText(const char *sdPath);

}  // namespace storage
