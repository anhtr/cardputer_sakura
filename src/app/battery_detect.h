// Battery state from voltage alone: averages, H/M/L phase, charging guess and
// "battery switched off". Plain C++ with no Arduino calls, so it can be tested
// on a computer: feed it readings with read() and look at the public fields.
//
// Why voltage alone: the Cardputer ADV has no fuel gauge. The only thing the
// firmware can measure is battery voltage, through a 100k/100k divider on
// GPIO10. The TP4057 charger's CHRG/STDBY pins are not connected and USB 5 V
// reaches no GPIO, so charging can't be read directly either.
#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>

namespace battery {

enum class Phase : uint8_t { Unknown, High, Mid, Low };

// Voltage (mV) to state of charge (%) for a typical LiPo cell under a light
// load like this device's. Only a guide: cells differ and age.
inline int percentFromMv(float mv) {
    struct P { int mv, pct; };
    static constexpr P kCurve[] = {
        {3300, 0},  {3500, 5},  {3610, 10}, {3690, 20}, {3730, 30}, {3770, 40},
        {3800, 50}, {3850, 60}, {3910, 70}, {3980, 80}, {4060, 90}, {4150, 100},
    };
    constexpr int n = sizeof(kCurve) / sizeof(kCurve[0]);
    if (mv <= kCurve[0].mv) return 0;
    if (mv >= kCurve[n - 1].mv) return 100;
    for (int i = 1; i < n; i++) {
        if (mv <= kCurve[i].mv) {
            const P &a = kCurve[i - 1], &b = kCurve[i];
            return a.pct + (int)((mv - a.mv) * (b.pct - a.pct) / (b.mv - a.mv));
        }
    }
    return 100;
}

class Detector {
public:
    // ---- results (read these) ----
    float mv       = 0;      // smoothed voltage, 0 = no reading yet
    Phase phase    = Phase::Unknown;
    bool charging  = false;
    bool noBatt    = false;  // battery switched off, running on USB
    uint32_t version = 0;    // goes up whenever anything shown changes

    // ---- tuning ----
    static constexpr uint32_t kSecondMs = 1000;
    // Phases. Each boundary has 20 mV of hysteresis so the phase does not
    // flicker when the voltage sits right on it.
    //   High: upper slope, 100% to 50%   (above 3.80 V)
    //   Mid:  flat plateau, 50% to ~15%  (3.65 V to 3.80 V)
    //   Low:  start of the cliff         (below 3.65 V): plug in soon
    static constexpr int kPlateauMv = 3800;
    static constexpr int kCliffMv   = 3650;
    static constexpr int kHystMv    = 20;
    // Charging guess.
    //   Plug in:  the load moves to USB and current flows in, so the voltage
    //             steps up: one-second means well above both the short and
    //             the long average for a few seconds in a row. (Comparing with
    //             the long average too means a voltage recovering after a
    //             heavy load is not mistaken for a plug-in.)
    //   Unplug:   while charging, the reverse step down. While not charging,
    //             a step down is just load and is only averaged.
    //   Already plugged in at boot (no step to see): a steady rise over the
    //             last 10 minutes, which doesn't happen on battery.
    // When charging finishes the voltage stops rising and slowly settles; the
    // falling trend then clears it.
    static constexpr int kStepMv     = 60;
    static constexpr int kStepSecs   = 5;
    static constexpr uint32_t kTrendMs = 60000;
    static constexpr int kTrendN     = 11;  // 11 minute averages = 10 minutes
    static constexpr int kRiseMv     = 15;
    static constexpr int kFallMv     = 10;
    // Battery switched off. With the side switch off and USB plugged in, the
    // battery is disconnected (two back-to-back MOSFETs) and GPIO10 measures
    // the charger's output with no battery on it. Not tested on a device yet;
    // such chargers usually give either no valid reading, or a fast sawtooth
    // near 4.05 to 4.2 V, many times a second. A real battery moves slowly,
    // so 5 seconds that are invalid, or high with a wide spread inside the
    // second, mean "switched off"; 5 normal seconds end it. Only USB can power
    // the device in that state, so switching back on shows charging at once.
    static constexpr int kNoBattRangeMv = 120;
    static constexpr int kNoBattMinMv   = 3950;
    static constexpr int kNoBattSecs    = 5;

    // Feed one raw reading (mV, as read, even if nonsense). Call often, about
    // every 10 ms. `now` is milliseconds since boot.
    void read(uint32_t now, int raw) {
        if (secEnd_ == 0) secEnd_ = now + kSecondMs;
        if (raw < 2500 || raw > 5000) {
            bad_++;
        } else {
            if (good_ == 0 || raw < lo_) lo_ = raw;
            if (good_ == 0 || raw > hi_) hi_ = raw;
            sum_ += raw;
            good_++;
        }
        if ((int32_t)(now - secEnd_) < 0) return;
        secEnd_   = now + kSecondMs;
        bool valid = good_ >= bad_;
        second(now, valid, valid ? sum_ / good_ : 0, valid ? hi_ - lo_ : 0);
        good_ = bad_ = 0;
        sum_  = 0;
    }

    int percent() const { return percentFromMv(mv); }

private:
    float slow_ = 0;  // much slower average (~8 min), for the plug-in test
    uint32_t secEnd_ = 0;
    int good_ = 0, bad_ = 0, lo_ = 0, hi_ = 0;
    float sum_ = 0;
    int stepUp_ = 0, stepDown_ = 0;
    int noBattSecs_ = 0, okSecs_ = 0;
    float trend_[kTrendN];
    int trendLen_ = 0;
    uint32_t trendNext_ = 0;

    void set(bool &field, bool value) {
        if (field != value) { field = value; version++; }
    }

    void updatePhase() {
        Phase p = mv >= kPlateauMv ? Phase::High : mv >= kCliffMv ? Phase::Mid : Phase::Low;
        switch (phase) {  // stay put unless clearly past the boundary
            case Phase::High:
                if (p != Phase::High && mv > kPlateauMv - kHystMv) p = Phase::High;
                break;
            case Phase::Mid:
                if (p == Phase::High && mv < kPlateauMv + kHystMv) p = Phase::Mid;
                if (p == Phase::Low && mv > kCliffMv - kHystMv) p = Phase::Mid;
                break;
            case Phase::Low:
                if (p != Phase::Low && mv < kCliffMv + kHystMv) p = Phase::Low;
                break;
            case Phase::Unknown: break;
        }
        if (p != phase) { phase = p; version++; }
    }

    void restart() {
        mv = slow_ = 0;
        stepUp_ = stepDown_ = 0;
        trendLen_ = 0;
        phase = Phase::Unknown;
        version++;
    }

    void trendPush(float v) {
        if (trendLen_ == kTrendN) {
            memmove(trend_, trend_ + 1, sizeof(float) * (kTrendN - 1));
            trendLen_--;
        }
        trend_[trendLen_++] = v;
        if (trendLen_ < kTrendN) return;
        float change = trend_[kTrendN - 1] - trend_[0];
        // Charging rises at a steady pace; a battery recovering after a heavy
        // load also rises, but most of it in the first minutes. So the rise
        // must continue through the last 5 minutes too.
        float late = trend_[kTrendN - 1] - trend_[kTrendN / 2];
        if (change >= kRiseMv && late >= kRiseMv * 0.4f) set(charging, true);
        else if (change <= -kFallMv) set(charging, false);
    }

    // One second of readings: mean, spread (max - min), and whether most
    // readings were valid.
    void second(uint32_t now, bool valid, float m, int range) {
        bool looksNone = !valid || (m >= kNoBattMinMv && range >= kNoBattRangeMv);
        if (looksNone) {
            okSecs_ = 0;
            if (!noBatt && ++noBattSecs_ >= kNoBattSecs) {
                set(noBatt, true);
                set(charging, false);
                restart();
            }
            return;  // never average these in
        }
        noBattSecs_ = 0;
        if (noBatt) {
            if (++okSecs_ < kNoBattSecs) return;
            set(noBatt, false);
            set(charging, true);  // switched on while USB powers the device
            restart();
        }

        if (mv <= 0) {
            mv = slow_ = m;
            trendNext_ = now + kTrendMs;
            updatePhase();
            version++;
            return;
        }

        // A step: several seconds in a row far from the average.
        float diff = m - mv;
        bool up    = !charging && m - std::max(mv, slow_) > kStepMv;
        bool down  = charging && diff < -kStepMv;
        stepUp_    = up ? stepUp_ + 1 : 0;
        stepDown_  = down ? stepDown_ + 1 : 0;
        if (stepUp_ >= kStepSecs || stepDown_ >= kStepSecs) {
            set(charging, stepUp_ > 0);
            mv = slow_ = m;  // follow the step at once
            stepUp_ = stepDown_ = 0;
            trendLen_ = 0;   // the old trend is from before the step
            updatePhase();
            version++;
            return;
        }
        // While a possible step is being confirmed, hold the averages still,
        // or they would creep toward the new level and hide the step.
        if (stepUp_ || stepDown_) return;
        // Otherwise average over roughly the last 20 seconds (and 500 for the
        // slow one).
        mv += diff * 0.05f;
        slow_ += (m - slow_) * 0.002f;
        updatePhase();

        if ((int32_t)(now - trendNext_) >= 0) {
            trendNext_ = now + kTrendMs;
            trendPush(mv);
        }
    }
};

}  // namespace battery
