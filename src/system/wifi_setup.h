// Wi-Fi setup typed on the Cardputer keyboard, saved in flash. PROTECTED: see CLAUDE.md.
#pragma once
#include <Arduino.h>

namespace wifi_setup {

// Connects with saved credentials. If there are none, or they fail and
// interactive is true, walks the user through picking a network.
// Returns true when connected. The user can press Fn+` to skip (offline).
bool connect(bool interactive);

// Shows the network picker even if credentials are saved.
bool reconfigure();

bool isConnected();

// True if a network has been saved before.
bool hasSaved();

}  // namespace wifi_setup
