// Helpers for "MAJOR.MINOR.yymmddNNN" version strings.
#pragma once
#include <Arduino.h>

namespace version_name {

// "0.2.261129001" -> "0.2". Anything without two dots is returned as is.
inline String shortName(const String &full) {
    int first = full.indexOf('.');
    int second = first < 0 ? -1 : full.indexOf('.', first + 1);
    return second < 0 ? full : full.substring(0, second);
}

}  // namespace version_name
