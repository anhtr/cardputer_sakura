#include "g0_button.h"

#include <M5Cardputer.h>

#include "screen_power.h"

namespace g0_button {

void tick() {
    if (M5.BtnA.wasSingleClicked()) screen_power::toggle();
}

}  // namespace g0_button
