// System entry point. PROTECTED: see CLAUDE.md. Features are Lua apps in apps/.
//
// Boot order:
//   1. boot_guard   - starts the safety timer if this is a fresh, unconfirmed build
//                     (this firmware runs as the launcher's guest, see
//                     system/launcher_link.h; a power-on starts the launcher,
//                     which is also the recovery path)
//   2. Wi-Fi        - starts connecting to a saved network in the background
//                     (none saved: offline, set up later in Settings)
//   3. app_setup()  - the home screen (src/app), which runs Lua apps from the SD card
// Then loop() runs boot_guard, the background update check, and app_loop().
#include <M5Cardputer.h>

#include "app/app.h"
#include "app/events.h"
#include "app/lora_lab.h"
#include "app/sys_input.h"
#include "system/boot_guard.h"
#include "system/config.h"
#include "system/launcher_link.h"
#include "system/secrets.h"
#include "system/storage.h"
#include "system/ui.h"
#include "system/updater.h"
#include "system/wifi_setup.h"

namespace {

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
    ui::footer("Power off/on: launcher");
}

}  // namespace

void setup() {
    Serial.begin(115200);
    boot_guard::begin();

    auto cfgM5 = M5.config();
    M5Cardputer.begin(cfgM5, true);

    // If the screen was not recognized, every drawing call would crash and the
    // device would reboot forever. Stop here instead and say why on USB serial
    // (esptool-js Console, 115200). A fresh build that halts here never
    // becomes "healthy", so the boot guard returns to the launcher after 60 s.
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

    // Updates and rollback go through the launcher, so without it there is no
    // safe way to update. Say so instead of carrying on.
    if (!launcher_link::present()) {
        ui::screen("No launcher");
        ui::line(0, "This firmware runs under the", TFT_RED);
        ui::line(1, "Sakura launcher. Flash", TFT_RED);
        ui::line(2, "launcher-full.bin over USB,", TFT_RED);
        ui::line(3, "then install firmware.bin.", TFT_RED);
        ui::footer("See launcher/README.md");
        while (true) delay(1000);
    }

    lora_lab::deselect();  // a plugged-in LoRa cap shares the SD card's bus (ADR 0036)
    storage::mount();  // apps live on the SD card; fine if there is none
    splash();

    // Start connecting to a saved network in the background and go straight
    // to the home screen (issue #1); the update check and the clock wait for
    // it. With no saved network, carry on offline: networks are added in
    // Settings > Wi-Fi settings. Never block here, or the boot guard would
    // roll a fresh build back.
    secrets::resume();  // a passphrase change cut short finishes first
    events::begin();    // the event log listens before Wi-Fi starts (ADR 0021)
    wifi_setup::start();

    app_setup();
}

void loop() {
    M5Cardputer.update();  // the app must NOT call this again
    sys_input::tick();     // screen-off mode, G0; may hold back the keys
    boot_guard::tick();
    wifi_setup::tick();
    if (updater::tick()) app_redraw();
    app_loop();
}
