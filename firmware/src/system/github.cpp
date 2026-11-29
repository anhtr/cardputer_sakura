#include "github.h"

#include "config.h"

namespace github {

bool hasRepo() { return strlen(FW_REPO) > 0; }

String assetUrl(const char *asset) {
    // "latest/download" always points at the newest non-prerelease release,
    // so no GitHub API call (and no API rate limit) is needed.
    return String("https://github.com/") + FW_REPO + "/releases/latest/download/" + asset;
}

bool begin(HTTPClient &http, NetworkClientSecure &client, const String &url) {
    client.useBuiltinCACertBundle();  // real TLS verification, Mozilla root store
    http.setFollowRedirects(HTTPC_FORCE_FOLLOW_REDIRECTS);  // github.com -> asset CDN
    http.setUserAgent(String("cardputer-fw/") + FW_VERSION);
    http.setTimeout(20000);
    return http.begin(client, url);
}

bool fetchManifest(Manifest &out) {
    out = Manifest();
    NetworkClientSecure client;
    HTTPClient http;
    if (!begin(http, client, assetUrl(cfg::kVersionAsset))) return false;
    int code = http.GET();
    if (code != HTTP_CODE_OK) {
        Serial.printf("[github] version.txt HTTP %d\n", code);
        http.end();
        return false;
    }
    String body = http.getString();
    http.end();

    // Lines of key=value, e.g.
    // "fw=261129001\napps=261128010\nfw_name=0.2.261129001\napps_name=0.1.261128010\nsha=abc123"
    int start = 0;
    while (start < (int)body.length()) {
        int end = body.indexOf('\n', start);
        if (end < 0) end = body.length();
        String line = body.substring(start, end);
        line.trim();
        int eq = line.indexOf('=');
        if (eq > 0) {
            String key   = line.substring(0, eq);
            String value = line.substring(eq + 1);
            if (key == "fw") out.fw = value.toInt();
            if (key == "apps") out.apps = value.toInt();
            if (key == "fw_name") out.fwName = value;
            if (key == "apps_name") out.appsName = value;
        }
        start = end + 1;
    }
    return out.fw >= 0;
}

}  // namespace github
