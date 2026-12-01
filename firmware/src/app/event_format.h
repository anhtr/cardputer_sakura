// The event log's CSV row (events.h). Plain C++ with no Arduino calls, so it
// can be tested on a computer (tests/test_event_log.py).
#pragma once
#include <cstdint>
#include <cstdio>
#include <ctime>

namespace events {

constexpr const char *kHeader = "boot,uptime_ms,utc,event,detail,fw_version,activity,app_version\n";

struct Row {
    unsigned boot;
    uint32_t uptimeMs;
    uint32_t utc;  // seconds since 1970, 0 = clock not set yet
    const char *event;
    const char *detail;
    const char *fwVersion;
    const char *activity;
    const char *appVersion;  // "" when no app runs
};

// Text that goes into a column: commas, quotes and line breaks become spaces
// so they cannot shift or split the columns. In place.
inline void sanitize(char *s) {
    for (; *s; s++) {
        if (*s == ',' || *s == '"' || *s == '\n' || *s == '\r') *s = ' ';
    }
}

// One line, ending in "\n". The text fields must already be sanitized.
// Returns the length, or 0 if it did not fit.
inline int formatRow(char *out, size_t size, const Row &r) {
    char utc[24] = "";
    if (r.utc) {
        time_t t = (time_t)r.utc;
        struct tm tm;
        gmtime_r(&t, &tm);
        strftime(utc, sizeof(utc), "%Y-%m-%dT%H:%M:%SZ", &tm);
    }
    int n = snprintf(out, size, "%u,%u,%s,%s,%s,%s,%s,%s\n", r.boot, (unsigned)r.uptimeMs, utc,
                     r.event, r.detail, r.fwVersion, r.activity, r.appVersion);
    return n > 0 && (size_t)n < size ? n : 0;
}

}  // namespace events
