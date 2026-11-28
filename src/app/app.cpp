// Starter app. Replace freely: this folder is yours (and your agents').
#include "app.h"

#include <M5Cardputer.h>
#include <WiFi.h>

#include "../system/config.h"
#include "../system/ui.h"
#include "../system/updater.h"
#include "../system/wifi_setup.h"

namespace {

void drawHome() {
    ui::screen("Hello, Cardputer");
    ui::line(0, "Firmware v" + String(FW_VERSION), TFT_GREEN);
    ui::line(1, wifi_setup::isConnected() ? "Wi-Fi: " + WiFi.SSID() : String("Wi-Fi: offline"),
             TFT_LIGHTGREY);
    ui::line(3, "u  check for updates");
    ui::line(4, "w  change Wi-Fi");
    ui::footer("Updates also install on their own");
}

}  // namespace

void app_setup() { drawHome(); }

void app_redraw() { drawHome(); }

void app_loop() {
    auto &kb = M5Cardputer.Keyboard;
    if (kb.isChange() && kb.isPressed()) {
        if (kb.isKeyPressed('u')) {
            updater::checkNow(/*interactive=*/true);
            drawHome();
        } else if (kb.isKeyPressed('w')) {
            wifi_setup::reconfigure();
            drawHome();
        }
    }
    delay(5);
}
