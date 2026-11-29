// System entry point. PROTECTED: see CLAUDE.md. Features are Lua apps in apps/.
//
// Boot order:
//   1. boot_guard   - starts the safety timer if this is a fresh, unconfirmed build
//                     (as the launcher's guest, see system/launcher_link.h)
//   2. Wi-Fi        - saved network, or the keyboard setup screen on first boot
//   3. recovery     - hold "r" while powering on to reinstall the latest release
//   4. app_setup()  - the launcher (src/app), which runs Lua apps from the SD card
// Then loop() runs boot_guard, the background update check, and app_loop().
#include <M5Cardputer.h>

#include "app/app.h"
#include "system/boot_guard.h"
#include "system/config.h"
#include "system/launcher_link.h"
#include "system/storage.h"
#include "system/ui.h"
#include "system/updater.h"
#include "system/wifi_setup.h"

namespace {

bool recoveryKeyHeld() {
    // Sample the keyboard for a moment right after power-on.
    uint32_t start = millis();
    while (millis() - start < 400) {
        M5Cardputer.update();
        if (M5Cardputer.Keyboard.isKeyPressed('r')) return true;
        delay(10);
    }
    return false;
}

void splash() {
    ui::screen("Cardputer");
    ui::line(0, "Firmware " + String(FW_VERSION_NAME));
    ui::line(1, strlen(FW_REPO) ? String(FW_REPO) : String("(no update repo)"), TFT_DARKGREY);
    if (boot_guard::isPendingVerify()) ui::line(3, "New build: checking it runs...", TFT_YELLOW);
    if (boot_guard::rolledBackThisBoot()) {
        ui::line(3, "Update " + String(boot_guard::badVersion()) + " failed,", TFT_RED);
        ui::line(4, "went back to this build.", TFT_RED);
        delay(3000);
    }
    // Under the launcher, a power-on starts the launcher, which is the recovery path.
    ui::footer(launcher_link::present() ? "Power off/on: launcher" : "Hold r at power-on: recovery");
}

}  // namespace

void setup() {
    Serial.begin(115200);
    boot_guard::begin();

    auto cfgM5 = M5.config();
    M5Cardputer.begin(cfgM5, true);

    // If the screen was not recognized, every drawing call would crash and the
    // device would reboot forever. Stop here instead and say why on USB serial
    // (esptool-js Console, 115200). A fresh OTA build that halts here never
    // becomes "healthy", so the boot guard rolls it back after 60 s.
    auto board = M5.getBoard();
    Serial.printf("[boot] fw %s (%d), board id %d, display %dx%d\n", FW_VERSION_NAME, (int)FW_VERSION, (int)board,
                  (int)M5.Display.width(), (int)M5.Display.height());
    if (M5.Display.width() == 0 ||
        (board != m5::board_t::board_M5CardputerADV && board != m5::board_t::board_M5Cardputer)) {
        while (true) {
            Serial.printf("[boot] Display not detected (board id %d). Halted.\n", (int)board);
            delay(2000);
        }
    }

    ui::begin();
    storage::mount();  // apps live on the SD card; fine if there is none
    splash();

    bool recovery = recoveryKeyHeld();

    // First boot (nothing saved) shows the Wi-Fi picker; later boots just try the
    // saved network and carry on offline if it is not around. Never block a fresh
    // build here, or the boot guard would roll it back.
    bool askForWifi = recovery || (!wifi_setup::hasSaved() && !boot_guard::isPendingVerify());
    wifi_setup::connect(askForWifi);

    if (recovery) {
        updater::reinstallLatest();  // does not return if it installs
    }

    app_setup();

    // TEMPORARY: deliberate crash to test the launcher's rollback to good.bin.
    // Revert this in the next release.
    delay(3000);
    abort();
}

void loop() {
    M5Cardputer.update();  // the app must NOT call this again
    boot_guard::tick();
    if (updater::tick()) app_redraw();
    app_loop();
}
