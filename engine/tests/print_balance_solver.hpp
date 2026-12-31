// Shared by the Metal calibration driver and the host-only spectral patch test.
// Fixed cyan, damped two-axis Newton solve following Negs print_balance.rs.
#pragma once
#include <algorithm>
#include <array>
#include <cmath>

namespace print_balance {
using std::size_t;
using Pair = std::array<double, 2>;
constexpr std::array<float, 7> kRamp = {
    0.184f / 8, 0.184f / 4, 0.184f / 2, 0.184f, 0.184f * 2, 0.184f * 4, 0.184f * 8,
};
// Half-stop samples omitted from the calibration screen. Midgrey is still
// measured separately and excluded from the holdout ramp score.
constexpr std::array<float, kRamp.size()> kHoldoutRamp = {
    0.032526912f, 0.065053824f, 0.130107648f, 0.184f, 0.260215295f, 0.520430591f, 1.040861182f,
};
constexpr size_t kMid = kRamp.size() / 2;
using Ramp = std::array<Pair, kRamp.size()>;

inline double length(const Pair& r) { return std::hypot(r[0], r[1]); }

inline double ramp_error(const Ramp& ramp, bool holdout) {
    double error = 0;
    for (size_t i = 0; i < ramp.size(); ++i)
        if (!holdout || i != kMid) error += length(ramp[i]);
    return error / (ramp.size() - (holdout ? 1 : 0));
}

struct SolveResult {
    Pair shifts{};
    Ramp before{}, after{};
};

template <typename Measure>
bool solve(Measure measure, Pair low, Pair high, SolveResult& result) {
    if (!measure(result.shifts, result.before)) return false;
    result.after = result.before;
    for (int iteration = 0; iteration < 20 && length(result.after[kMid]) > 1e-5; ++iteration) {
        Pair derivative[2];
        for (size_t c = 0; c < 2; ++c) {
            Pair left = result.shifts, right = result.shifts;
            left[c] = std::max(low[c], left[c] - 0.1);
            right[c] = std::min(high[c], right[c] + 0.1);
            Ramp l, r;
            if (!measure(left, l) || !measure(right, r)) return false;
            for (size_t i = 0; i < 2; ++i)
                derivative[c][i] = (r[kMid][i] - l[kMid][i]) / (right[c] - left[c]);
        }
        const auto& [m_r, m_b] = derivative[0];
        const auto& [y_r, y_b] = derivative[1];
        const auto& [r, b] = result.after[kMid];
        const double det = m_r * y_b - m_b * y_r;
        if (!std::isfinite(det) || std::abs(det) < 1e-12) break;
        const Pair step = {(y_r * b - y_b * r) / det, (m_b * r - m_r * b) / det};

        bool improved = false;
        for (double scale = 1; scale >= 1.0 / 128; scale *= 0.5) {
            const Pair trial = {
                std::clamp(result.shifts[0] + scale * step[0], low[0], high[0]),
                std::clamp(result.shifts[1] + scale * step[1], low[1], high[1]),
            };
            Ramp measured;
            if (!measure(trial, measured)) return false;
            if (length(measured[kMid]) < length(result.after[kMid])) {
                result.shifts = trial;
                result.after = measured;
                improved = true;
                break;
            }
        }
        if (!improved) break;
    }
    return true;
}

}  // namespace print_balance
