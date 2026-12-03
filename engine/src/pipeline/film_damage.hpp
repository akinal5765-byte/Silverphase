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
// Explicit format, never inferred from the cropped aspect ratio or emulsion.
enum class Format : uint32_t { super8 = 8, mm16 = 16, still35 = 35, medium = 120 };
// Keep the first reference available for matched A/B proofs. The second
// version is opt-in until photographed results, not just math, are reviewed.
enum class Shape { legacy, organic35 };
struct Mark {
    float x, y;                    // centre / start of scratch, mm
    float half_width, span;        // dust half-height / scratch length, mm
    float strength;                // signed: transmission loss or highlight
    float drift;                   // across-axis displacement over the scratch
    uint32_t shape_seed = 0;        // independent of placement and opacity
};
struct Layout {
    std::vector<Mark> dust;
    std::vector<Mark> scratches;
    Shape shape = Shape::legacy;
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
// Integrate across the thin direction analytically so a line or fibre
// between two pixel centres does not vanish at preview sizes. Sample only
// the covered interval in the along direction.
template<class F>
inline float integrate(float lo, float hi, float a, float b, F&& f) {
    const float first = std::max(lo, a), last = std::min(hi, b);
    if (first >= last) return 0.f;
    constexpr int steps = 8;
    float sum = 0.f;
    for (int i = 0; i < steps; ++i)
        sum += f(first + (last - first) * ((float(i) + .5f) / steps));
    return sum * ((last - first) / ((hi - lo) * steps));
}

inline float dust_coverage(const Mark& m, float xl, float xh, float yl, float yh) {
    if (xh <= m.x - 2.f*m.half_width || xl >= m.x + 2.f*m.half_width) return 0.f;
    const float v = float(m.shape_seed & 255u) / 255.f;
    const float side = m.shape_seed & 256u ? 1.f : -1.f;
    // One asymmetric body and a smaller attached lobe, not equal circles.
    // A soft core and a ragged perimeter are both formed in film coordinates.
    return integrate(yl, yh, m.y - m.span, m.y + m.span, [&](float y) {
        const float t = (y - m.y) / m.span;
        const float body = std::sqrt(std::max(0.f, 1.f - t*t));
        const float width = m.half_width * body *
            (.70f + .14f*std::sin(9.f*t + 6.f*v) + .09f*std::sin(17.f*t - 4.f*v));
        const float centre = m.x + side*m.half_width*(.20f*t + .17f*t*t);
        const float core = width > 0.f ? tent_coverage(xl, xh, centre, width) : 0.f;
        const float lobe = std::max(0.f, 1.f - std::abs((t - .33f) / .47f));
        const float shoulder = lobe > 0.f ?
            .58f*lobe*tent_coverage(xl, xh, centre + side*.55f*m.half_width, .53f*m.half_width) : 0.f;
        return std::max(core, shoulder) * (.79f + .21f*std::sin(4.f*t + 3.f*v));
    });
}

inline float scratch_coverage(const Mark& m, float xl, float xh, float yl, float yh) {
    const float reach = std::abs(m.drift) + 3.f*m.half_width;
    if (yh <= m.y-reach || yl >= m.y+reach) return 0.f;
    const float phase = float(m.shape_seed & 255u) * (6.2831853f / 256.f);
    // Still 35 mm film moves along its long edge in this reference.
    return integrate(xl, xh, m.x, m.x + m.span, [&](float x) {
        const float t = (x - m.x) / m.span;
        const float end = std::min(1.f, std::min(t / .11f, (1.f-t) / .19f));
        const float waviness = std::sin(5.7f*t + phase) - std::sin(phase);
        const float yc = m.y + t*m.drift + .52f*m.half_width*waviness;
        const float width = m.half_width * (.66f + .30f*std::sin(10.3f*t+phase));
        const float breakup = .52f + .48f*std::sin(16.f*t + phase);
        const float shoulder = .14f*tent_coverage(yl, yh, yc + .60f*width, 1.7f*width);
        return end * breakup * (tent_coverage(yl, yh, yc, width) + shoulder);
    });
}
}  // namespace detail

inline Layout make_layout(Gate gate, Options options, Response response,
                          Format format = Format::still35, Shape shape = Shape::legacy) {
    Layout layout;
    if (format == Format::still35) layout.shape = shape;
    if (!detail::valid_axis(gate.width_mm) || !detail::valid_axis(gate.height_mm))
        return layout;

    // Calibratable artistic presets, not measurements. Small frames show
    // handling marks more prominently; avoid area-proportional counts, which
    // make large formats look dirtier. Geometry still uses physical mm.
    const uint32_t salt = uint32_t(format) * 0xad90777du;
    const int specks = format == Format::super8 ? 34 : format == Format::mm16 ? 26 :
                      format == Format::still35 ? 19 : 14;
    const int scratch_candidates = format == Format::super8 ? 4 :
                                   format == Format::mm16 ? 3 : 2;
    const float scratch_chance = format == Format::super8 ? .86f :
                                 format == Format::mm16 ? .76f :
                                 format == Format::still35 ? .58f : .47f;
    if (options.dust) {
        detail::Random rng{options.seed ^ salt ^ 0x673ea981u};
        const int count = specks + int(rng.next() * 5.f) - 2;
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
                                   polarity < dark_chance ? -amount : amount, 0.f, rng.state});
        }
    }
    if (options.scratches) {
        detail::Random rng{options.seed ^ salt ^ 0x25fa7283u};
        layout.scratches.reserve(std::size_t(scratch_candidates) * 2);
        for (int i = 0; i < scratch_candidates; ++i) {
            if (rng.next() >= scratch_chance) continue;
            const float x = (.08f + rng.next() * .84f) * gate.width_mm;
            const float y = (.06f + rng.next() * .83f) * gate.height_mm;
            const float width = .009f + .016f * rng.next();
            const float length_draw = rng.next();
            // Length in mm, not a fraction of frame height. Only use a
            // fraction as an artistic upper bound for the default scan look.
            const float span = std::min(.45f + 4.15f * length_draw * length_draw,
                                        gate.height_mm * .56f);
            const float polarity = rng.next();
            const float opacity = .045f + .095f * rng.next();
            const float drift = (rng.next() - .5f) * .09f;
            const float sign = polarity < (response == Response::reversal ? .77f : .32f)
                                   ? -1.f : 1.f;
            const float broken = rng.next();
            const float split = .38f + rng.next() * .20f;
            if (layout.shape == Shape::organic35) {
                const float reach = std::min(span * .53f, gate.width_mm - x);
                const auto add = [&](float from, float to, float width_scale, float strength_scale) {
                    const float start = x + reach*from;
                    const float length = std::min(reach*(to-from), gate.width_mm-start);
                    if (length > 0.f)
                        layout.scratches.push_back({start, y+drift*from, width*width_scale,
                            length, opacity*sign*strength_scale, drift*(to-from), rng.state});
                };
                if (reach > .60f && broken < .71f) {
                    const float gap = .08f + .12f * broken;
                    add(0.f, split, 1.f, 1.f);
                    add(split+gap, 1.f, .74f, .64f);
                } else {
                    add(0.f, 1.f, 1.f, 1.f);
                }
            } else if (span > 1.2f && broken < .62f) {
                const float gap = .07f + .08f * broken;
                const float second = split + gap;
                layout.scratches.push_back({x, y, width, span * split,
                                            opacity * sign, drift * split});
                layout.scratches.push_back({x + drift * second, y + span * second,
                                            width * .80f, span * (1.f - second),
                                            opacity * sign * .68f, drift * (1.f - second)});
            } else {
                layout.scratches.push_back({x, y, width, span, opacity * sign, drift});
            }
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
    if (layout.shape == Shape::organic35) {
        for (const Mark& m : layout.dust)
            out.add(m.strength, detail::dust_coverage(m, xl, xh, yl, yh));
        for (const Mark& m : layout.scratches)
            out.add(m.strength, detail::scratch_coverage(m, xl, xh, yl, yh));
        return out;
    }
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
