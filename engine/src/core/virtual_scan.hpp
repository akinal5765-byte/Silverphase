// Opt-in virtual-negative experiment. No photograph, paper, camera filter,
// user development setting, fitted per-image white or external LUT is an
// input to the calibration. See performance/VIRTUAL-NEGATIVE-STUDY.md.
#pragma once

#include <algorithm>
#include <cmath>
#include <numbers>

#include "digital_intermediate.hpp"

namespace spk::virtual_scan {

// In a plane orthogonal to the neutral axis, fit a vector correction to
// square-root chromaticity. There is deliberately no constant term.
// The common component of the correction restores relative brightness
// between colours; this is not just a hue rotation.
struct Fit {
    static constexpr int n = 9;
    double gram[n][n + 3] = {};

    void add(const double z[3], const double target[3], double weight) {
        const double u = (z[0] - z[2]) / std::sqrt(2.);
        const double v = (z[0] - 2. * z[1] + z[2]) / std::sqrt(6.);
        const double f[] = {u, v, u*u, v*v, u*v, u*u*u, v*v*v, u*v*v, v*u*u};
        for (int i = 0; i < n; ++i) {
            for (int j = 0; j < n; ++j) gram[i][j] += weight * f[i] * f[j];
            for (int c = 0; c < 3; ++c) gram[i][n+c] += weight * f[i] * (target[c] - z[c]);
        }
    }

    bool append_to(Vec& wedge) {
        // The ridge shrinks weakly constrained directions towards Lab 16.
        const double ridge = .003 * .5 * (gram[0][0] + gram[1][1]);
        if (!(ridge > 1e-10)) return false;
        for (int i = 0; i < n; ++i) gram[i][i] += ridge;
        // Positive definite after regularisation. Solve all three channels
        // together; this 9x12 system exists only during pipeline setup.
        for (int i = 0; i < n; ++i) {
            const double pivot = gram[i][i];
            if (!(pivot > 1e-12)) return false;
            for (int j = i; j < n+3; ++j) gram[i][j] /= pivot;
            for (int k = 0; k < n; ++k) {
                if (k == i) continue;
                const double factor = gram[k][i];
                for (int j = i; j < n+3; ++j) gram[k][j] -= factor * gram[i][j];
            }
        }
        // Do not "correct" an unusual palette by amplifying weakly
        // identifiable directions. Across the public profiles the residual
        // coefficient norm is 0.65...1.26 for ordinary fits but 3.37...6.08
        // for Phoenix / Metropolis / Turquoise. A rejected fit keeps the
        // unextended wedge and the entire Lab 16 rendering, not a second LUT.
        double norm2 = 0.;
        for (const auto& row : gram)
            for (int c = 0; c < 3; ++c) norm2 += row[n+c] * row[n+c];
        if (!std::isfinite(norm2)) return false;
        if (norm2 > 2. * 2.) return true;

        // Nine padded RGB vectors follow the normal wedge in this build only.
        for (const auto& row : gram) {
            for (int c = 0; c < 3; ++c) wedge.push_back(row[n+c]);
            wedge.push_back(0.);
        }
        return true;
    }
};

inline bool calibrate(const auto& patch, double midgray, DigitalScanConstants& scan) {
    Fit fit;
    auto reference = [&](const double d[3], double ref[4]) {
        const double u = std::clamp((d[0]+d[1]+d[2]) * scan.scale/3., 0., double(scan.count-1));
        const size_t k = std::min(size_t(u), scan.count-2);
        for (int c = 0; c < 4; ++c)
            ref[c] = std::lerp(scan.wedge[4*k+c], scan.wedge[4*k+4+c], u-double(k));
    };

    // Equal mean linear input, not equal per-channel exposure. Anchor the
    // target on the SAME stock's developed grey at each stop. A complete
    // inversion back to scene RGB would undo the film's tone scale.
    constexpr double tau = 2. * std::numbers::pi;
    for (int ev = -2; ev <= 3; ++ev) {
        const double e = std::ldexp(midgray, ev);
        const double grey[] = {e, e, e};
        double gd[3], gref[4];
        patch(grey, gd);
        reference(gd, gref);
        if (!(gref[3] > 1e-8)) continue;
        for (double radius : {.10, .22, .35, .50, .70, .95, 1.32}) {
            for (int h = 0; h < 24; ++h) {
                double rgb[3];
                for (int c = 0; c < 3; ++c)
                    rgb[c] = std::pow(10., .58 * radius * std::cos(tau * (h/24. + c/3.)));
                const double normalize = 3. * e / (rgb[0]+rgb[1]+rgb[2]);
                for (double& x : rgb) x *= normalize;
                double d[3], ref[4], diff[3], log_rgb[3], chroma[3];
                patch(rgb, d);
                reference(d, ref);
                if (!(ref[3] > 1e-8)) continue;
                for (int c = 0; c < 3; ++c) diff[c] = (d[c] - ref[c]) / scan.chroma_gamma;
                scan.matrix.apply(diff, log_rgb);
                for (int c = 0; c < 3; ++c) chroma[c] = std::pow(10., log_rgb[c]);
                const double avg = (chroma[0]+chroma[1]+chroma[2])/3.;
                const double q = (log_rgb[0]+log_rgb[1]+log_rgb[2])/3.;
                double z[3], target[3], norm2 = 0.;
                for (int c = 0; c < 3; ++c) {
                    z[c] = std::sqrt(chroma[c] / avg);
                    target[c] = std::sqrt((rgb[c]/e) * (gref[3]/ref[3]) / avg);
                    norm2 += (log_rgb[c] - q) * (log_rgb[c] - q);
                }
                // Avoid letting the most saturated patches dominate the fit.
                fit.add(z, target, 1. / (.035 + norm2));
            }
        }
    }
    return fit.append_to(scan.wedge);
}

}  // namespace spk::virtual_scan
