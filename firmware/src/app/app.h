// The app interface. main.cpp calls these; everything you build lives behind them.
#pragma once

// Called once at boot, while Wi-Fi connects in the background. Must return
// within a few seconds.
void app_setup();

// Called over and over. Keep each call short (well under a second) and never
// call M5Cardputer.update() here; main.cpp already did, so just read
// M5Cardputer.Keyboard.
void app_loop();

// Called after a system screen (update prompt, Wi-Fi reconnect) has drawn over
// the display. Repaint everything.
void app_redraw();
