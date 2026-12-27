#include "gps_assist.h"

#include <HTTPClient.h>
#include <M5Cardputer.h>
#include <NetworkClientSecure.h>
#include <Preferences.h>
#include <SD.h>
#include <esp_heap_caps.h>
#include <miniz.h>  // the inflate code in the chip's ROM
#include <sys/time.h>

#include <memory>
#include <new>

#include "../system/boot_guard.h"
#include "../system/storage.h"
#include "../system/ui.h"
#include "../system/wifi_setup.h"
#include "clock_sync.h"
#include "events.h"

namespace gps_assist {

using namespace gps_orbits;

namespace {

constexpr const char *kPrefs = "gps_assist";
constexpr const char *kDir   = "/sakura_cache";  // not in /files_sakura: that one is synced
constexpr const char *kFile  = "/sakura_cache/gps_orbits.bin";
constexpr const char *kNew   = "/sakura_cache/gps_orbits.new";

constexpr uint32_t kConnectMs  = 8000;
// For the time, once connected. An answer often takes up to 7 s, or the request
// is lost, and SNTP itself asks again only after about 15 s (ADR 0041).
constexpr uint32_t kClockMs    = 20000;
constexpr uint32_t kClockAskMs = 7000;
constexpr uint32_t kDownloadMs = 20000;  // the whole download
constexpr uint32_t kStallMs    = 4000;
constexpr uint32_t kAgainMs    = 10 * 60 * 1000;  // after no Wi-Fi, so no wait at every start outdoors
constexpr uint32_t kMaxPlain   = 2 * 1024 * 1024;
// Still free once the download has its own memory: the TLS connection takes up
// to about 50 KB, and what then runs short could reset the device.
constexpr size_t kTlsFree = 60 * 1024;

bool s_on = false;
String s_app;
bool s_place = false;
int s_lat10 = 0, s_lon10 = 0;
uint32_t s_failedAt = 0;  // 0: not
// What the card has, so asking costs no read.
CacheHead s_cache;
uint32_t s_toe[kSats];
bool s_cacheRead = false;

bool cancel() {
    boot_guard::tick();
    return ui::pollKey() && ui::isEscape(M5Cardputer.Keyboard.keysState());
}

// The time now in GPS seconds; 0 if the clock was not set since power-on.
uint32_t now() { return clock_sync::known() ? gpsTime(time(nullptr)) : 0; }

void readCache() {
    if (s_cacheRead) return;
    s_cacheRead = true;
    s_cache     = CacheHead();
    if (!storage::mount()) return;
    File f = SD.open(kFile, FILE_READ);
    if (!f) return;
    uint8_t b[kEntry];
    CacheHead h;
    bool ok = f.read(b, CacheHead::kSize) == CacheHead::kSize && h.read(b);
    for (uint32_t i = 0; ok && i < h.count; i++) {
        ok       = f.read(b, kEntry) == kEntry;
        s_toe[i] = get32(b);
    }
    f.close();
    if (ok) s_cache = h;
}

bool writeCache(const Rinex &r, uint32_t when) {
    if (!storage::mount()) return false;
    SD.mkdir(kDir);
    File f = SD.open(kNew, FILE_WRITE);
    if (!f) return false;
    uint8_t b[kEntry];
    CacheHead h;
    h.fetched = when;
    h.count   = r.count();
    h.write(b);
    bool ok = f.write(b, CacheHead::kSize) == CacheHead::kSize;
    for (int s = 1; s <= kSats && ok; s++) {
        if (!r.record(s)) continue;
        put32(b, r.toe(s));
        memcpy(b + 4, r.record(s), kRecord);
        ok = f.write(b, kEntry) == kEntry;
    }
    f.close();
    // A cut between the two leaves no copy, and the next start downloads again.
    if (ok) {
        SD.remove(kFile);
        ok = SD.rename(kNew, kFile);
    }
    if (!ok) SD.remove(kNew);
    s_cacheRead = false;
    return ok;
}

// What one download needs, about 46 KB; the TLS connection needs as much again.
// The home screen has that with Wi-Fi on, an app would not.
struct Work {
    static constexpr size_t kWindow = TINFL_LZ_DICT_SIZE;  // 32 KB: how far deflate looks back
    std::unique_ptr<uint8_t[]> window{new (std::nothrow) uint8_t[kWindow]};
    std::unique_ptr<tinfl_decompressor> inflate{new (std::nothrow) tinfl_decompressor};
    std::unique_ptr<Rinex> rinex{new (std::nothrow) Rinex};
    size_t at = 0;
    uint32_t plain = 0;
    GzipHead head;
    bool headDone = false, done = false;

    bool ready() const { return window && inflate && rinex; }

    // The next piece of the file. False if it is no such file.
    bool feed(const uint8_t *p, size_t n) {
        while (n && !headDone) {
            GzipHead::Result r = head.feed(*p++);
            n--;
            if (r == GzipHead::Bad) return false;
            if (r == GzipHead::Done) {
                headDone = true;
                tinfl_init(inflate.get());
            }
        }
        while (!done && headDone) {
            size_t in = n, out = kWindow - at;
            tinfl_status st = tinfl_decompress(inflate.get(), p, &in, window.get(), window.get() + at, &out,
                                               TINFL_FLAG_HAS_MORE_INPUT);
            rinex->feed((const char *)window.get() + at, out);
            at = (at + out) & (kWindow - 1);
            plain += out;
            p += in;
            n -= in;
            if (st < TINFL_STATUS_DONE || plain > kMaxPlain) return false;
            if (st == TINFL_STATUS_DONE) done = true;
            else if (st == TINFL_STATUS_NEEDS_MORE_INPUT) break;
        }
        return true;
    }
};

// Null if it worked, else what went wrong. "not there": no file for that day.
const char *download(const char *url, Work &w, uint32_t &bytes) {
    NetworkClientSecure client;
    HTTPClient http;
    client.useBuiltinCACertBundle();
    client.setHandshakeTimeout(8);  // seconds
    http.setConnectTimeout(4000);
    http.setTimeout(4000);
    http.setUserAgent("cardputer-fw");
    if (!http.begin(client, url)) return "bad url";
    uint32_t t0 = millis();
    int code    = http.GET();
    boot_guard::tick();
    if (code == HTTP_CODE_NOT_FOUND || code == HTTP_CODE_FORBIDDEN) return "not there";
    if (code != HTTP_CODE_OK) return code > 0 ? "server error" : "no connection";
    NetworkClient *stream = http.getStreamPtr();
    int size              = http.getSize();
    uint8_t buf[512];
    uint32_t last = millis(), drawn = 0;
    const char *err = nullptr;
    while (!err && !w.done && (size < 0 || bytes < (uint32_t)size)) {
        if (cancel()) err = "skipped";
        else if (millis() - t0 > kDownloadMs || millis() - last > kStallMs) err = "too slow";
        size_t avail = stream->available();
        if (!avail) {
            if (!http.connected()) err = "cut off";
            delay(1);
            continue;
        }
        int n = stream->read(buf, min(avail, sizeof(buf)));
        if (n <= 0) continue;
        bytes += n;
        last = millis();
        if (!w.feed(buf, n)) err = "not an orbit file";
        if (size > 0 && millis() - drawn > 200) {
            drawn = millis();
            ui::progress(bytes * 100 / size);
        }
    }
    if (!err && !w.done) err = "cut off";
    http.end();
    return err;
}

const char *fetch(Work &w, uint32_t &bytes, int &count) {
    if (heap_caps_get_free_size(MALLOC_CAP_INTERNAL) < kTlsFree) return "not enough memory";
    char u[96];
    time_t utc = time(nullptr);
    url(u, sizeof(u), utc, 0);
    const char *err = download(u, w, bytes);
    if (err && !strcmp(err, "no connection")) {  // once more: Wi-Fi may have just come up
        delay(500);
        err = download(u, w, bytes);
    }
    if (err && !strcmp(err, "not there")) {
        url(u, sizeof(u), utc, 1);
        err = download(u, w, bytes);
    }
    if (err) return err;
    count = w.rinex->count();
    if (!count) return "no orbits in it";
    return writeCache(*w.rinex, gpsTime(utc)) ? nullptr : "sd card error";
}

}  // namespace

void begin() {
    Preferences p;
    p.begin(kPrefs, true);
    s_on    = p.getBool("on", false);
    s_app   = p.getString("app", "");
    s_place = p.isKey("lat10") && p.isKey("lon10");
    s_lat10 = p.getShort("lat10", 0);
    s_lon10 = p.getShort("lon10", 0);
    p.end();
}

bool on() { return s_on; }

bool setOn(bool v, const char *&err) {
    if (v == s_on) return true;
    Preferences p;
    if (!p.begin(kPrefs, false)) {
        err = "could not save";
        return false;
    }
    if (v) {
        p.putBool("on", true);
        p.putString("app", s_app);
    } else {
        p.clear();  // the place too
        s_place = false;
        s_lat10 = s_lon10 = 0;
        if (storage::mount()) {
            SD.remove(kFile);
            SD.remove(kNew);
        }
        s_cache     = CacheHead();
        s_cacheRead = true;
    }
    p.end();
    s_on       = v;
    s_failedAt = 0;
    events::log("gps_orbits", v ? "option on" : "option off, erased");
    return true;
}

void usedBy(const String &folder) {
    if (folder == s_app) return;
    s_app = folder;
    if (!s_on) return;  // saved when it is switched on
    Preferences p;
    p.begin(kPrefs, false);
    p.putString("app", s_app);
    p.end();
}

void beforeApp(const String &folder) {
    if (!s_on || folder != s_app) return;
    readCache();
    uint32_t t = now();
    if (t && s_cache.count && t - s_cache.fetched < kRefreshS) return;
    if (s_failedAt && millis() - s_failedAt < kAgainMs) return;
    if (!wifi_setup::isConnected() && !wifi_setup::hasSaved()) return;

    ui::screen("GPS orbit data");
    ui::footer("Fn+Esc skip");
    uint32_t t0 = millis(), bytes = 0;
    int count       = 0;
    const char *err = nullptr;
    // Its memory first: with Wi-Fi on there may be no piece left that is long enough.
    std::unique_ptr<Work> w{new (std::nothrow) Work};
    if (!w || !w->ready()) {
        w.reset();
        wifi_setup::off();
        w.reset(new (std::nothrow) Work);
        if (!w || !w->ready()) err = "not enough memory";
    }
    if (!err && !wifi_setup::isConnected()) {
        ui::line(0, "Connecting to Wi-Fi...");
        if (!wifi_setup::on(kConnectMs, cancel)) err = "no Wi-Fi";
    }
    if (!err && !clock_sync::known()) {
        ui::line(0, "Setting the clock...    ");
        uint32_t w0 = millis(), asked = w0;
        clock_sync::resync();
        while (!err && !clock_sync::known()) {
            if (cancel()) err = "skipped";
            else if (millis() - w0 > kClockMs) err = "no clock";
            else if (millis() - asked > kClockAskMs) {
                asked = millis();
                clock_sync::resync();
            }
            delay(20);
        }
    }
    if (!err) {
        ui::line(0, "Getting GPS orbits...   ");
        err = fetch(*w, bytes, count);
    }
    unsigned free = heap_caps_get_free_size(MALLOC_CAP_INTERNAL) / 1024;
    unsigned most = heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL) / 1024;
    w.reset();
    s_failedAt = err && !strcmp(err, "no Wi-Fi") ? max<uint32_t>(millis(), 1) : 0;
    char d[40];
    if (err) snprintf(d, sizeof(d), "failed: %s, %u/%u KB", err, free, most);
    else snprintf(d, sizeof(d), "%d satellites, %u KB, %u ms", count, (unsigned)(bytes / 1024), (unsigned)(millis() - t0));
    events::log("gps_orbits", d);
    if (err && strcmp(err, "skipped")) {
        ui::line(1, String("No new data: ") + err, TFT_YELLOW);
        ui::line(2, info().satellites ? "The last data is still good" : "Starting without it");
        delay(1500);
    }
}

void notePlace(int lat10, int lon10) {
    if (!s_on || (s_place && lat10 == s_lat10 && lon10 == s_lon10)) return;
    s_place = true;
    s_lat10 = lat10;
    s_lon10 = lon10;
    Preferences p;
    p.begin(kPrefs, false);
    p.putShort("lat10", (int16_t)lat10);
    p.putShort("lon10", (int16_t)lon10);
    p.end();
}

int load(uint8_t *records, const char *&why) {
    uint32_t t = now();
    if (!s_on || !t) {
        why = s_on ? "no clock" : "off";
        return 0;
    }
    readCache();
    why = "no orbits";
    if (!s_cache.count) return 0;
    File f = SD.open(kFile, FILE_READ);
    if (!f) return 0;
    uint8_t b[kEntry];
    int n   = 0;
    bool ok = f.read(b, CacheHead::kSize) == CacheHead::kSize;
    for (uint32_t i = 0; ok && i < s_cache.count; i++) {
        if (f.read(b, kEntry) != kEntry) break;
        if (usable(get32(b), t)) memcpy(records + kRecord * n++, b + 4, kRecord);
    }
    f.close();
    if (!n) why = "orbits too old";
    return n;
}

bool aid(uint8_t out[kAid]) {
    if (!clock_sync::known()) return false;
    struct timeval tv;
    gettimeofday(&tv, nullptr);
    aidIni(out, s_place, s_lat10, s_lon10, gpsTime(tv.tv_sec), tv.tv_usec);
    return true;
}

Info info() {
    Info i = {s_on, s_place, 0, -1};
    if (!s_on) return i;
    readCache();
    uint32_t t = now();
    if (!s_cache.count || !t) return i;
    i.ageMin = t > s_cache.fetched ? (t - s_cache.fetched) / 60 : 0;
    for (uint32_t k = 0; k < s_cache.count; k++) i.satellites += usable(s_toe[k], t);
    return i;
}

}  // namespace gps_assist
