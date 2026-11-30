// System settings for the update machinery. PROTECTED: see CLAUDE.md.
#pragma once
#include <stdint.h>

// Injected by scripts/version.py at build time.
// FW_VERSION is the build code (yymmddNNN): a plain number, compared to decide
// what is newer. FW_VERSION_NAME is the full "MAJOR.MINOR.yymmddNNN" for people.
#ifndef FW_VERSION
#define FW_VERSION 0
#endif
#ifndef FW_VERSION_NAME
#define FW_VERSION_NAME "0.0.0"
#endif
#ifndef FW_REPO
#define FW_REPO ""
#endif

namespace cfg {

// How often a running device checks GitHub for a newer release.
constexpr uint32_t kUpdateCheckIntervalMs = 6UL * 60UL * 60UL * 1000UL;  // 6 hours

// A due background check waits this long for Wi-Fi (turning it on if it was
// off) without drawing anything. If it does not connect, the check is tried
// again after kUpdateRetryMs.
constexpr uint32_t kUpdateWifiWaitMs = 20000;
constexpr uint32_t kUpdateRetryMs    = 30UL * 60UL * 1000UL;  // 30 minutes

// When an update is found automatically, the user gets this many seconds to
// press any key to postpone it before it installs on its own.
constexpr uint32_t kAutoInstallCountdownS = 10;

// A freshly installed build is kept only after its main loop has run this long.
constexpr uint32_t kHealthyAfterMs = 20000;

// If a fresh build is not healthy by this point (hung, stuck in setup), the
// device reboots and the bootloader returns to the previous build.
constexpr uint32_t kBootWatchdogMs = 60000;

// Release asset names. The CI workflow uploads files with exactly these names.
constexpr const char *kVersionAsset  = "version.txt";  // fw=, apps=, fw_name=, apps_name=, sha=
constexpr const char *kFirmwareAsset = "firmware.bin";
constexpr const char *kAppsAsset     = "apps.pak";

}  // namespace cfg
