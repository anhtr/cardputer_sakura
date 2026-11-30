// The device passphrase: encrypts secrets kept on the SD card (Wi-Fi
// passwords now; anything else later). PROTECTED: see CLAUDE.md. ADR 0019.
//
// The user types a passphrase once (Settings > Device passphrase). It is
// turned into a key (PBKDF2-HMAC-SHA256, salt on the card), and the key is
// kept in flash, so the passphrase is not asked again on this device. The
// card holds only the salt and a check value (passphrase.json), so the card
// or a synced copy of it does not reveal the secrets. After a reflash or on
// another device, typing the passphrase once unlocks them again.
//
// What it does not protect against: someone with the device itself (the
// flash, and so the key, can be read over USB), or a weak passphrase (anyone
// with the card can try guesses on a computer).
//
// Adding a new kind of secret: store it with encrypt()/decrypt(), and add
// its owner to kOwners in secrets.cpp, so it is re-saved when the
// passphrase is set, changed or removed, and reloaded when it is unlocked.
#pragma once
#include <string>

namespace secrets {

enum class State {
    None,      // no passphrase set: secrets are stored in plain text
    Locked,    // set, but this device does not have the key yet: type it
    Unlocked,  // set, and the key is in this device's flash
};
State state();

constexpr size_t kMinLength = 8;

// Encrypts with the device key: "v1:...". False (out untouched) unless
// Unlocked.
bool encrypt(const std::string &plain, std::string &out);

// Decrypts a "v1:..." string. False if locked, or it was made with another
// passphrase, or it was changed.
bool decrypt(const std::string &env, std::string &out);

bool isEncrypted(const std::string &s);

// Whether owners should encrypt what they save now: true when Unlocked,
// except while the passphrase is being removed (then they save plain text).
bool encryptOnSave();

// Finishes a passphrase change that a power cut or a failed save left half
// done (both keys are kept until then). Call once at boot, after the SD card
// is mounted and before Wi-Fi starts. Quick: no key derivation.
void resume();

// The "Device passphrase" settings screen: set, unlock, change, remove, or
// start over after forgetting it.
void settings();

// Asks for the passphrase and unlocks (used where a locked secret is
// needed, e.g. a locked Wi-Fi network). True if it is unlocked afterwards.
bool unlockPrompt();

}  // namespace secrets
