#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstddef>
#include <vector>

namespace spk::film_damage {

// Film-gate coordinates in millimetres after orienting the source, before
// editing/crop/overscan. These are intentionally unrelated to output pixels.
struct Gate { float width_mm, height_mm; };
struct Options { bool dust = false; bool scratches = false; uint32_t seed = 0; };

// An artistic response, not measured emulsion properties. Handling damage is
// not an inherent ISO/stock attribute; only the look of a trace adapts here.
enum class Response { colour_negative, reversal, silver_bw };
struct Mark {
    float x, y;                    // centre / start of scratch, mm
    float half_width, span;        // dust half-height / scratch length, mm
    float strength;                // signed: transmission loss or highlight
    float drift;                   // horizontal shift over the scratch
};
struct Layout {
    std::vector<Mark> dust;
    std::vector<Mark> scratches;
};

namespace detail {
// Explicit integer PRNG: output is independent of the standard library and
// of which effect is enabled. Keep the sequence stable for saved edits.
struct Random {
    uint32_t state;
    float next() {
        state += 0x9e3779b9u;
        uint32_t n = state;
        n = (n ^ (n >> 16)) * 0x85ebca6bu;
        n = (n ^ (n >> 13)) * 0xc2b2ae35u;
        return float((n ^ (n >> 16)) >> 8) * (1.f / 16777216.f);
    }
};

inline bool valid_axis(float v) { return std::isfinite(v) && v >= 1.f && v <= 300.f; }

// Integral of max(1 - abs(t), 0) from -infinity to t.
inline float tent_integral(float t) {
    if (t <= -1.f) return 0.f;
    if (t >= 1.f) return 1.f;
    if (t <= 0.f) { const float a = t + 1.f; return .5f * a * a; }
    const float a = 1.f - t;
    return 1.f - .5f * a * a;
}

inline float tent_coverage(float lo, float hi, float centre, float radius) {
    if (hi <= centre - radius || lo >= centre + radius) return 0.f;
    const float a = (lo - centre) / radius, b = (hi - centre) / radius;
    // Avoid cancellation on very fine grids. If both endpoints are on one
    // linear segment, evaluating the midpoint is the exact box average.
    if ((a >= -1.f && b <= 0.f) || (a >= 0.f && b <= 1.f))
        return 1.f - std::abs((a + b) * .5f);
    return (tent_integral(b) - tent_integral(a)) * (radius / (hi - lo));
}
}  // namespace detail

inline Layout make_layout(Gate gate, Options options, Response response) {
    Layout layout;
    if (!detail::valid_axis(gate.width_mm) || !detail::valid_axis(gate.height_mm))
        return layout;

    const float frame_area = gate.width_mm * gate.height_mm;
    if (options.dust) {
        detail::Random rng{options.seed ^ 0x673ea981u};
        const int count = std::clamp(int(frame_area * .034f + .5f), 8, 180);
        layout.dust.reserve(std::size_t(count));
        for (int i = 0; i < count; ++i) {
            const float x = rng.next() * gate.width_mm;
            const float y = rng.next() * gate.height_mm;
            const float shape = rng.next();
            const float size = .017f + .085f * shape * shape;
            const float height = size * (.40f + rng.next() * .78f);
            const float polarity = rng.next();
            const float opacity = rng.next();
            // Always consume the same draws; changing stock keeps positions.
            const float dark_chance = response == Response::reversal ? .84f :
                                      response == Response::silver_bw ? .57f : .38f;
            const float amount = (.07f + opacity * .17f) *
                                 (response == Response::silver_bw ? 1.15f : 1.f);
            layout.dust.push_back({x, y, size, height,
                                   polarity < dark_chance ? -amount : amount, 0.f});
        }
    }
    if (options.scratches) {
        detail::Random rng{options.seed ^ 0x25fa7283u};
        const int count = 1 + int(rng.next() * 2.f);
        layout.scratches.reserve(std::size_t(count));
        for (int i = 0; i < count; ++i) {
            const float x = (.08f + rng.next() * .84f) * gate.width_mm;
            const float y = (-.12f + rng.next() * .90f) * gate.height_mm;
            const float width = .009f + .021f * rng.next();
            const float span = (.12f + .63f * rng.next()) * gate.height_mm;
            const float polarity = rng.next();
            const float opacity = .045f + .095f * rng.next();
            const float drift = (rng.next() - .5f) * .09f;
            const float sign = polarity < (response == Response::reversal ? .77f : .32f)
                                   ? -1.f : 1.f;
            layout.scratches.push_back({x, y, width, span, opacity * sign, drift});
        }
    }
    return layout;
}

// Visible source rect in millimetres mapped to the actual image area at this
// tier. Width/height count the pixels of that area, not border/overscan.
// Calling strips with absolute x/y makes their result identical to full-frame.
struct Raster {
    float x0, y0, x1, y1;
    uint32_t width, height;
    uint32_t clockwise_turns = 0;
};

struct Coverage {
    float dark = 0.f;
    float light = 0.f;
    void add(float strength, float area) {
        float& a = strength < 0.f ? dark : light;
        a = std::max(a, std::abs(strength) * area);
    }
};

// CPU reference evaluator for the future shader. Not used on the render thread.
// Outside the picture gate, the compositor must skip sampling altogether.
inline Coverage sample(const Layout& layout, Raster r, uint32_t x, uint32_t y) {
    Coverage out;
    if (x >= r.width || y >= r.height || !(r.x1 > r.x0) || !(r.y1 > r.y0)) return out;
    uint32_t source_w = r.width, source_h = r.height;
    switch (r.clockwise_turns % 4u) {
        case 1u: { const auto old_x = x; x = y; y = r.width - 1u - old_x;
                   std::swap(source_w, source_h); break; }
        case 2u: x = r.width - 1u - x; y = r.height - 1u - y; break;
        case 3u: { const auto old_x = x; x = r.height - 1u - y; y = old_x;
                   std::swap(source_w, source_h); break; }
        default: break;
    }
    const float dx = (r.x1 - r.x0) / float(source_w);
    const float dy = (r.y1 - r.y0) / float(source_h);
    const float xl = r.x0 + float(x) * dx, xh = r.x0 + float(x + 1) * dx;
    const float yl = r.y0 + float(y) * dy, yh = r.y0 + float(y + 1) * dy;
    if (!(xh > xl && yh > yl)) return out;
    using detail::tent_coverage;
    for (const Mark& m : layout.dust) {
        const float a = tent_coverage(xl, xh, m.x, m.half_width);
        if (a > 0.f) out.add(m.strength, a * tent_coverage(yl, yh, m.y, m.span));
    }
    for (const Mark& m : layout.scratches) {
        const float taper = tent_coverage(yl, yh, m.y + m.span * .5f, m.span * .5f);
        if (taper == 0.f) continue;
        const float t = std::clamp(((yl + yh) * .5f - m.y) / m.span, 0.f, 1.f);
        const float xc = m.x + t * m.drift;
        out.add(m.strength, taper * tent_coverage(xl, xh, xc, m.half_width));
    }
    return out;
}

// Linear-light reference. Bright dust targets diffuse white without clipping
// HDR highlights; dark dust attenuates. With both effects off, return exactly
// the original input (including extended linear values).
inline float composite(float channel, Coverage coverage) {
    if (coverage.dark == 0.f && coverage.light == 0.f) return channel;
    return channel * (1.f - coverage.dark) +
           coverage.light * std::max(0.f, 1.f - channel);
}

}  // namespace spk::film_damage
