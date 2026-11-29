#include "app_sync.h"

#include <SD.h>

#include "config.h"
#include "github.h"
#include "storage.h"
#include "ui.h"

namespace app_sync {

namespace {

constexpr const char *kVersionFile = "/apps/.bundle_version";
constexpr const char *kNameFile    = "/apps/.bundle_name";

String readSmallFile(const String &path) {
    File f = SD.open(path, FILE_READ);
    if (!f) return "";
    String s = f.readStringUntil('\n');
    f.close();
    s.trim();
    return s;
}

bool safeRelPath(const String &p) {
    if (p.length() == 0 || p.length() > 120 || p[0] == '/' || p.indexOf("..") >= 0) return false;
    for (size_t i = 0; i < p.length(); i++) {
        char c = p[i];
        if (!(isAlphaNumeric(c) || c == '/' || c == '_' || c == '-' || c == '.' || c == ' ')) return false;
    }
    return p.indexOf('/') > 0;  // must live inside an app folder
}

// Receives the apps.pak byte stream (HTTPClient::writeToStream handles
// chunked transfer for us) and unpacks it file by file.
class PakWriter : public Stream {
public:
    bool ok() const { return _state == State::Done && !_error; }
    size_t files() const { return _files; }

    size_t write(uint8_t b) override { return write(&b, 1); }

    size_t write(const uint8_t *data, size_t len) override {
        size_t i = 0;
        while (i < len && !_error && _state != State::Done) {
            if (_state == State::Data) {
                size_t n = min(len - i, _remaining);
                if (n && _file.write(data + i, n) != n) return fail("SD write failed");
                i += n;
                _remaining -= n;
                if (_remaining == 0) finishFile();
            } else {
                char c = (char)data[i++];
                if (c != '\n') {
                    if (_line.length() > 200) return fail("bad bundle");
                    _line += c;
                    continue;
                }
                onLine();
                _line = "";
            }
        }
        return _error ? 0 : len;
    }

    // Unused Stream input side.
    int available() override { return 0; }
    int read() override { return -1; }
    int peek() override { return -1; }
    void flush() override {}

    String error;

private:
    enum class State { Magic, Path, Size, Data, Done };
    State _state     = State::Magic;
    bool _error      = false;
    String _line, _path;
    size_t _remaining = 0;
    size_t _files     = 0;
    File _file;

    size_t fail(const char *why) {
        if (_file) _file.close();
        error  = why;
        _error = true;
        return 0;
    }

    void onLine() {
        switch (_state) {
            case State::Magic:
                if (_line != "CPK1") fail("not an app bundle");
                _state = State::Path;
                break;
            case State::Path:
                if (_line == "END") {
                    _state = State::Done;
                    break;
                }
                if (!safeRelPath(_line)) {
                    fail("unsafe path in bundle");
                    break;
                }
                _path  = String(storage::kAppsRel) + "/" + _line;
                _state = State::Size;
                break;
            case State::Size: {
                _remaining = (size_t)_line.toInt();
                int slash  = _path.lastIndexOf('/');
                if (!storage::makeDirs(_path.substring(0, slash).c_str())) {
                    fail("cannot create folder");
                    break;
                }
                _file = SD.open(_path + ".part", FILE_WRITE);
                if (!_file) {
                    fail("cannot open file on SD");
                    break;
                }
                _state = State::Data;
                if (_remaining == 0) finishFile();
                break;
            }
            default:
                break;
        }
    }

    void finishFile() {
        _file.close();
        // Replace the old copy of this file with the new one.
        if (SD.exists(_path)) SD.remove(_path);
        if (!SD.rename(_path + ".part", _path)) {
            fail("cannot rename file on SD");
            return;
        }
        _files++;
        if (_files % 4 == 0) ui::line(1, String(_files) + " files");
        _state = State::Path;
    }
};

}  // namespace

uint32_t installedVersion() {
    if (!storage::mounted()) return 0;
    File f = SD.open(kVersionFile, FILE_READ);
    if (!f) return 0;
    uint32_t v = f.readString().toInt();
    f.close();
    return v;
}

String installedName() {
    if (!storage::mounted()) return "";
    String name = readSmallFile(kNameFile);
    if (name.length()) return name;
    uint32_t v = installedVersion();
    return v ? String(v) : String("");
}

String appVersion(const String &folder) {
    if (!storage::mounted()) return "";
    return readSmallFile(String(storage::kAppsRel) + "/" + folder + "/version.txt");
}

bool sync(uint32_t version, const String &name) {
    if (!storage::mount()) return false;
    ui::screen("Syncing apps");
    ui::line(0, "Downloading app bundle...");
    ui::footer("Do not remove the SD card");

    NetworkClientSecure client;
    HTTPClient http;
    if (!github::begin(http, client, github::assetUrl(cfg::kAppsAsset))) return false;
    int code = http.GET();
    if (code != HTTP_CODE_OK) {
        ui::line(2, "Download failed: HTTP " + String(code), TFT_RED);
        http.end();
        delay(2000);
        return false;
    }
    PakWriter pak;
    http.writeToStream(&pak);
    http.end();

    if (!pak.ok()) {
        ui::line(2, "Sync failed: " + (pak.error.length() ? pak.error : String("incomplete")), TFT_RED);
        delay(2500);
        return false;
    }
    File f = SD.open(kVersionFile, FILE_WRITE);
    if (f) {
        f.print(version);
        f.close();
    }
    if (SD.exists(kNameFile)) SD.remove(kNameFile);
    if (name.length()) {
        File n = SD.open(kNameFile, FILE_WRITE);
        if (n) {
            n.print(name);
            n.close();
        }
    }
    ui::line(2, "Installed " + String(pak.files()) + " files", TFT_GREEN);
    delay(600);
    return true;
}

}  // namespace app_sync
