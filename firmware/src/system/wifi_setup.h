// Wi-Fi: saved networks, connecting, and the settings screen. PROTECTED: see CLAUDE.md.
//
// Saved networks are kept on the SD card in /files_sakura/configs/wifi.json
// (survives a reflash, holds many networks; ADR 0018), plus the last one in
// flash for boots without the card. Nothing is required at boot: with no
// saved network the device simply stays offline until the user adds one in
// Settings > Wi-Fi settings.
#pragma once
#include <Arduino.h>

namespace wifi_setup {

// Connects to a saved network, showing "Connecting to Wi-Fi..." (Fn+` skips).
// If there is none, or it fails and interactive is true, opens settings().
// Returns true when connected.
bool connect(bool interactive);

// The Wi-Fi settings screen: the saved networks, "+ Add a network" (scan or
// type a name, then the password; Alt shows it), join one, Del to forget
// one. A locked network (device passphrase not typed yet) asks for it.
// Returns whether it is connected when the user leaves.
bool settings();

bool isConnected();

// True if a network has been saved before.
bool hasSaved();

// The three helpers everything else uses to turn Wi-Fi on and off (ADR 0017).
// Nothing outside this file calls WiFi.mode() or WiFi.begin() directly.

// Starts connecting in the background and returns at once (no screen). With
// several saved networks it scans and joins the strongest one seen. Does
// nothing if Wi-Fi is already on. Returns false if no network is saved.
bool start();

// Moves a background connection along (scan finished, out of range: look
// again). Call often from every main loop; cheap when there is nothing to do.
void tick();

// Connects to a saved network and waits up to timeoutMs (no screen; the
// caller shows one). Stops early, returning false, if cancel() returns true.
// Returns whether it is connected.
bool on(uint32_t timeoutMs, bool (*cancel)() = nullptr);

// Turns the radio off and frees the Wi-Fi driver's memory.
void off();

// Turns the radio on without joining a network, for an app that talks straight
// to other devices (ESP-NOW, ADR 0052). A network that was on is left first, and
// nothing scans or joins until off() and then start() or on(). False if the
// radio did not start.
bool startAlone();

// The radio is on (connected, trying to connect, or on alone).
bool isOn();

// For the device passphrase (secrets.h): hold every saved password in
// memory, save them again with the current key (or plain without one), and
// read them again after an unlock or a fresh start. Networks whose password
// cannot be read yet are listed as locked and skipped when connecting.
// hold and store return false on failure (file unreadable, no card,
// encryption failed); the passphrase change then keeps the old key.
bool holdSecrets();
bool storeSecrets();
void reloadSecrets();

}  // namespace wifi_setup
