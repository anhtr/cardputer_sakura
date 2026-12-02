// The rules of screen-off mode, with no hardware calls, so the host tests
// (tests/test_screen_off.py) can run them. screen_off.cpp feeds it the real
// keyboard and G0 state once a loop.
//
//   - While the screen is off, keys don't reach the app or the home screen.
//   - A new key press or a G0 press wakes the screen, but only once the screen
//     has been off for kEmbargoMs; earlier presses do nothing (accidental
//     presses right after turning it off).
//   - The press that wakes the screen is swallowed: keys stay hidden until
//     every key is released, and G0 is ignored until its click is over, so
//     the wake-up press can't also turn the screen off again.
//   - For kEmbargoMs after waking, presses are swallowed the same way: look
//     at the screen first, so impatient extra presses don't count.
//   - Keys an app allowed (allowedOnly: every pressed key is on its list) go
//     through to the app and don't wake the screen.
#pragma once

#include <stdint.h>

namespace screen_off {

constexpr uint32_t kEmbargoMs = 1000;

struct Input {
    uint32_t now;
    int keys;             // keys held now
    bool allowedOnly;     // keys > 0 and every one of them is allowed
    bool g0Pressed;       // G0 went down this loop
    bool g0Settled;       // G0 is up and past its click decision
};

struct Output {
    bool wake       = false;  // turn the screen on now
    bool keysForApp = true;   // the app / home screen may read the keyboard
    bool g0Free     = true;   // G0 bindings may run
};

class Logic {
public:
    bool isOff() const { return off_; }

    void enter(uint32_t now, int keysHeld) {
        off_   = true;
        since_ = now;
        prev_  = keysHeld;
        prevAllowedOnly_ = false;
    }
    // Back on, from code. The embargo after waking applies here too, unless
    // embargo is false: a system message that woke the screen itself should
    // take the first key (nobody pressed one to wake it).
    void leave(uint32_t now, bool embargo = true) {
        off_     = false;
        wokeAt_  = now;
        waking_  = embargo;
    }

    Output tick(const Input &in) {
        Output o;
        // A new press: more keys held, or the same number but an allowed key
        // was swapped for another between two loops.
        bool newKey = in.keys > prev_ || (in.keys > 0 && prevAllowedOnly_ && !in.allowedOnly);
        prev_            = in.keys;
        prevAllowedOnly_ = in.allowedOnly;
        if (off_) {
            bool ready = in.now - since_ >= kEmbargoMs;
            if (ready && in.g0Pressed) {
                o.wake    = true;
                absorbG0_ = true;
            } else if (ready && newKey && !in.allowedOnly) {
                o.wake = true;
            }
            if (o.wake) {
                leave(in.now);
                holdKeys_ = in.keys > 0;
                o.keysForApp = false;
                o.g0Free     = false;
                return o;
            }
            // With no key held the app may look (it sees nothing), which keeps
            // the keyboard's own change tracking in step.
            o.keysForApp = in.keys == 0 || in.allowedOnly;
            o.g0Free     = false;
            return o;
        }
        if (waking_ && in.now - wokeAt_ >= kEmbargoMs) waking_ = false;
        if (waking_) {
            // Anything pressed now is swallowed until it is let go.
            if (in.keys > 0) holdKeys_ = true;
            if (in.g0Pressed || !in.g0Settled) absorbG0_ = true;
            o.keysForApp = in.keys == 0;  // see above: keeps change tracking in step
            o.g0Free     = false;
            return o;
        }
        if (holdKeys_ && in.keys == 0) holdKeys_ = false;
        if (absorbG0_ && in.g0Settled) absorbG0_ = false;
        o.keysForApp = !holdKeys_;
        o.g0Free     = !absorbG0_;
        return o;
    }

private:
    bool off_       = false;
    uint32_t since_ = 0;
    int prev_       = 0;
    bool prevAllowedOnly_ = false;
    bool holdKeys_  = false;
    bool absorbG0_  = false;
    bool waking_    = false;
    uint32_t wokeAt_ = 0;
};

// Key codes, the same as the first value in M5Cardputer's key map
// (Keyboard.h); screen_off.cpp checks they still match.
namespace keycode {
constexpr uint8_t kBackspace = 0x2a, kTab = 0x2b, kEnter = 0x28, kFn = 0xff, kShift = 0x81,
                  kCtrl = 0x80, kAlt = 0x82, kOpt = 0x00;
}

// The physical key behind a keys.down() name: one character (lowercase, as
// printed on the key) or up/down/left/right/enter/space/backspace/tab/shift/
// ctrl/fn/alt/opt. Arrows are the ; . , / keys they're printed on. Returns
// false for an unknown name.
inline bool keyCodeFor(const char *name, uint8_t &code) {
    auto is = [&](const char *s) {
        const char *a = name;
        while (*a && *a == *s) a++, s++;
        return *a == 0 && *s == 0;
    };
    if (name[0] && !name[1]) {
        char c = name[0];
        if (c >= 'A' && c <= 'Z') c = c - 'A' + 'a';
        code = (uint8_t)c;
        return true;
    }
    if (is("up")) code = ';';
    else if (is("down")) code = '.';
    else if (is("left")) code = ',';
    else if (is("right")) code = '/';
    else if (is("space")) code = ' ';
    else if (is("enter")) code = keycode::kEnter;
    else if (is("backspace")) code = keycode::kBackspace;
    else if (is("tab")) code = keycode::kTab;
    else if (is("shift")) code = keycode::kShift;
    else if (is("ctrl")) code = keycode::kCtrl;
    else if (is("fn")) code = keycode::kFn;
    else if (is("alt")) code = keycode::kAlt;
    else if (is("opt")) code = keycode::kOpt;
    else return false;
    return true;
}

// The allowed keys, one bit per key code.
class KeySet {
public:
    void clear() {
        for (auto &w : bits_) w = 0;
    }
    void add(uint8_t c) { bits_[c >> 5] |= 1u << (c & 31); }
    bool has(uint8_t c) const { return bits_[c >> 5] & (1u << (c & 31)); }
    bool empty() const {
        for (auto w : bits_)
            if (w) return false;
        return true;
    }

private:
    uint32_t bits_[8] = {};
};

}  // namespace screen_off
