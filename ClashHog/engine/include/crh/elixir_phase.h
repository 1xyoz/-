#pragma once
#include <optional>

namespace crh {

enum class ElixirPhase { Single = 1, Double = 2, Triple = 3 };

// Detects x2 / x3 elixir and sudden death (overtime). Primary source is a rate read from game memory
// when the bridge has one; otherwise the rate is measured from our own elixir bar between spends,
// which needs nothing but the elixir value. Phases only go up within one battle.
class ElixirPhaseDetector {
public:
    struct Settings {
        double secondsPerElixir = 2.8;  // single-elixir regeneration period (game rule, override in config)
        double regulationSeconds = 180.0;
        double minWindow = 1.5;         // seconds of uninterrupted regeneration needed for one measurement
        double tolerance = 0.3;         // |measured multiplier - integer| must be below this
        int confirmations = 2;          // consecutive equal measurements before switching phase
    };

    struct Events {
        bool phaseChanged = false;
        bool overtimeStarted = false;
    };

    ElixirPhaseDetector() = default;
    explicit ElixirPhaseDetector(Settings s) : s_(s) {}

    Events Update(double time, float myElixir, std::optional<double> memoryRate = std::nullopt);
    void Reset();

    ElixirPhase Phase() const { return phase_; }
    bool Overtime() const { return overtime_; }
    double Rate() const { return static_cast<int>(phase_) / s_.secondsPerElixir; }
    const Settings& Config() const { return s_; }
    void SetConfig(const Settings& s) { s_ = s; }

private:
    bool Promote(int multiplier);

    Settings s_;
    ElixirPhase phase_ = ElixirPhase::Single;
    bool overtime_ = false;
    std::optional<double> segStartTime_;
    float segStartElixir_ = 0.0f;
    float lastElixir_ = 0.0f;
    int candidate_ = 0;
    int candidateCount_ = 0;
};

}  // namespace crh
