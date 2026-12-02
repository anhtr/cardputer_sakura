// Low battery: a warning, then the device turns itself off (deep sleep) to
// protect the battery. Thresholds and timing in low_battery_logic.h; ADR 0026.
//
// Turning the power switch off and on starts the launcher as usual (with the
// battery charged, or it turns off again a minute later).
#pragma once

namespace low_battery {

// Once per loop, from sys_input::tick(), so it runs on the home screen, in
// apps and in system screens alike. Cheap: looks at the battery once a second.
// May show the warning (a few seconds, any key closes it; returns true) or
// turn the device off (does not return).
bool tick();

// True once after the warning was shown over the home screen, so it redraws.
bool takeRedraw();

}  // namespace low_battery
