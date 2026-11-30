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

// The three helpers everything else uses to turn Wi-Fi on and off (ADR 0017).
// Nothing outside this file calls WiFi.mode() or WiFi.begin() directly.

// Starts connecting to the saved network in the background and returns at
// once (no screen). Does nothing if Wi-Fi is already on. Returns false if no
// network is saved.
bool start();

// Connects to the saved network and waits up to timeoutMs (no screen; the
// caller shows one). Stops early, returning false, if cancel() returns true.
// Returns whether it is connected.
bool on(uint32_t timeoutMs, bool (*cancel)() = nullptr);

// Turns the radio off and frees the Wi-Fi driver's memory.
void off();

// The radio is on (connected, or trying to connect).
bool isOn();

}  // namespace wifi_setup
