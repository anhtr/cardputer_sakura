#include "sys_input.h"

#include "g0_button.h"
#include "screen_off.h"

namespace sys_input {

namespace {
bool s_keys = true;
}

void tick() {
    s_keys = screen_off::tick();
    if (screen_off::g0Free()) g0_button::tick();
}

bool keysForApp() { return s_keys; }

}  // namespace sys_input
