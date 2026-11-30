// Tiny screen helpers shared by the system screens. PROTECTED: see CLAUDE.md.
// Apps may use these too, but must not change them.
#pragma once
#include <Arduino.h>
#include <M5Cardputer.h>

namespace ui {

void begin();

// Clears the screen and draws a title bar.
void screen(const String &title);

// Writes a line of text in the body (line 0 is just under the title bar).
void line(int row, const String &text, uint16_t color = TFT_WHITE);

// Writes a hint on the bottom row.
void footer(const String &text);

// Draws a progress bar on the bottom rows, 0 to 100.
void progress(int percent);

// Fn + ` on the Cardputer keyboard.
bool isEscape(const Keyboard_Class::KeysState &ks);

// One loop of a system screen: M5Cardputer.update(), then the system input
// hook (screen-off mode, G0; app/sys_input.h). Returns true when a key was
// just pressed and the system isn't holding the keyboard (screen off, or the
// wake-up wait). Use this instead of calling M5Cardputer.update() and
// Keyboard.isChange() yourself, so every screen behaves the same.
bool pollKey();

// Blocks until any key is pressed or timeoutMs passes. Returns true on a key.
bool waitForKey(uint32_t timeoutMs);

// Simple single-line text entry. Returns false if the user pressed Esc.
// With mask = true it is a secret field (see promptSecret).
bool prompt(const String &title, const String &label, String &value, bool mask);

// Entry for a secret (password, passphrase, key). Use this for every secret
// typed on the device, so they all behave the same: only the last typed
// character shows; holding Alt shows the whole text until Alt is released;
// a double click on Alt keeps it shown (another double click hides it).
// Alt types nothing here.
bool promptSecret(const String &title, const String &label, String &value);

}  // namespace ui
