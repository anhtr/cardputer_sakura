// Shared access to this repo's newest GitHub release. PROTECTED: see CLAUDE.md.
#pragma once
#include <Arduino.h>
#include <HTTPClient.h>
#include <NetworkClientSecure.h>

namespace github {

// Contents of version.txt in the newest release.
struct Manifest {
    long fw   = -1;  // firmware version (FW_VERSION of firmware.bin)
    long apps = -1;  // app bundle version (apps.pak)
};

bool hasRepo();

// "https://github.com/<repo>/releases/latest/download/<asset>"
String assetUrl(const char *asset);

// Sets up TLS verification, redirects and timeouts, then begins the request.
bool begin(HTTPClient &http, NetworkClientSecure &client, const String &url);

bool fetchManifest(Manifest &out);

}  // namespace github
