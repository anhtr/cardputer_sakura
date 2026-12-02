#include "sys_input.h"

#include "g0_button.h"
#include "low_battery.h"
#include "screen_off.h"
#include "../runtime/api.h"

namespace sys_input {

namespace {
bool s_keys = true;
}

void tick() {
    s_keys = screen_off::tick();
    if (screen_off::g0Free()) g0_button::tick();
    // May show the warning, or turn the device off (ADR 0026). After the
    // warning, the key that closed it must not reach the app.
    if (low_battery::tick()) s_keys = false;
    api::tick();  // `led_off` once the LED has stayed dark (ADR 0030)
}

bool keysForApp() { return s_keys; }

}  // namespace sys_input
