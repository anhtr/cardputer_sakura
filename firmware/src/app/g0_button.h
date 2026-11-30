// What the G0 button (GPIO0, next to the power switch) does after boot. Only
// the bindings live here; each action is its own module that other code can
// call too.
//
//   Single click   screen_off::enter()      #5
//   Double click   screenshot               #23 (todo)
//   Hold           quick menu               #24 (todo)
//   Hold + key     system shortcuts         #25 (todo)
//
// Waking from screen-off is part of screen-off mode itself (any key or G0),
// not a binding. While the screen is off, or while the press that woke it is
// still settling, these bindings don't run.
//
// A single click is known about 0.5 s after release, once M5Unified has ruled
// out a double click. Holding G0 at power-on is the chip's download mode, not
// something this sees.
#pragma once

namespace g0_button {

// Called by sys_input::tick() when G0 is free.
void tick();

}  // namespace g0_button
