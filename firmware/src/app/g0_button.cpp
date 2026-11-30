#include "g0_button.h"

#include <M5Cardputer.h>

#include "screen_off.h"

namespace g0_button {

void tick() {
    if (M5.BtnA.wasSingleClicked()) screen_off::enter();
}

}  // namespace g0_button
