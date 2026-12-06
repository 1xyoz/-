#include "crh/elixir_phase.h"

#include <cmath>

namespace crh {

void ElixirPhaseDetector::Reset() {
    phase_ = ElixirPhase::Single;
    overtime_ = false;
    segStartTime_.reset();
    candidate_ = 0;
    candidateCount_ = 0;
}

bool ElixirPhaseDetector::Promote(int multiplier) {
    if (multiplier <= static_cast<int>(phase_) || multiplier > 3) return false;
    phase_ = static_cast<ElixirPhase>(multiplier);
    return true;
}

ElixirPhaseDetector::Events ElixirPhaseDetector::Update(double time, float elixir, std::optional<double> memoryRate) {
    Events ev;
    if (!overtime_ && time >= s_.regulationSeconds) {
        overtime_ = true;
        ev.overtimeStarted = true;
    }

    if (memoryRate && std::isfinite(*memoryRate) && *memoryRate > 0.0) {
        const double k = *memoryRate * s_.secondsPerElixir;
        const double r = std::round(k);
        if (std::abs(k - r) < s_.tolerance) ev.phaseChanged = Promote(static_cast<int>(r));
        lastElixir_ = elixir;
        return ev;
    }

    // A spend (drop) or the cap (no regeneration visible) breaks the measurement segment.
    const bool spent = segStartTime_ && elixir < lastElixir_ - 0.05f;
    const bool capped = elixir >= 9.95f;
    if (!segStartTime_ || spent || capped || time < *segStartTime_) {
        segStartTime_ = capped ? std::nullopt : std::optional<double>(time);
        segStartElixir_ = elixir;
        lastElixir_ = elixir;
        return ev;
    }
    lastElixir_ = elixir;

    const double dt = time - *segStartTime_;
    const double de = static_cast<double>(elixir - segStartElixir_);
    if (dt < s_.minWindow || de < 0.4) return ev;

    const double k = de / dt * s_.secondsPerElixir;
    const double r = std::round(k);
    segStartTime_ = time;
    segStartElixir_ = elixir;
    if (r < 1.0 || r > 3.0 || std::abs(k - r) >= s_.tolerance) {
        candidateCount_ = 0;
        return ev;
    }
    const int m = static_cast<int>(r);
    candidateCount_ = (m == candidate_) ? candidateCount_ + 1 : 1;
    candidate_ = m;
    if (candidateCount_ >= s_.confirmations) ev.phaseChanged = Promote(m);
    return ev;
}

}  // namespace crh
