#include "../src/pipeline/film_damage.hpp"

#include <cstdlib>
#include <iostream>

using namespace spk::film_damage;

static void check(bool passed, const char* description) {
    if (!passed) { std::cerr << "FAIL: " << description << '\n'; std::exit(1); }
}
static bool same(Coverage a, Coverage b) { return a.dark == b.dark && a.light == b.light; }
static bool geometry(const Mark& a, const Mark& b) {
    return a.x == b.x && a.y == b.y && a.half_width == b.half_width &&
           a.span == b.span && a.drift == b.drift;
}

int main() {
    const Gate gate{36, 24};
    const Options both{true, true, 27};
    const Layout off = make_layout(gate, {}, Response::colour_negative);
    check(off.dust.empty() && off.scratches.empty(), "off is the default");
    check(composite(4.f, sample(off, {0, 0, 36, 24, 1, 1}, 0, 0)) == 4.f,
          "off is identity even with HDR");
    check(composite(4.f, {.10f, .20f}) > 1.f, "damage must not clip HDR highlights");

    const auto negative = make_layout(gate, both, Response::colour_negative);
    const auto repeat = make_layout(gate, both, Response::colour_negative);
    const auto slide = make_layout(gate, both, Response::reversal);
    const auto next = make_layout(gate, {true, true, 28}, Response::colour_negative);
    const auto only_dust = make_layout(gate, {true, false, 27}, Response::colour_negative);
    const auto only_scratches = make_layout(gate, {false, true, 27}, Response::colour_negative);
    check(negative.dust.size() > 10 && !negative.scratches.empty(), "layout is nonempty");
    check(negative.dust.size() == slide.dust.size() &&
          negative.dust.size() == only_dust.dust.size() &&
          negative.scratches.size() == only_scratches.scratches.size(), "stable counts");
    bool different_response = false;
    for (size_t i = 0; i < negative.dust.size(); ++i) {
        const Mark& m = negative.dust[i];
        check(geometry(m, repeat.dust[i]) && m.strength == repeat.dust[i].strength,
              "same seed is stable");
        check(geometry(m, slide.dust[i]) && geometry(m, only_dust.dust[i]) &&
              m.strength == only_dust.dust[i].strength, "stock and scratch switch do not move dust");
        different_response |= m.strength != slide.dust[i].strength;
    }
    for (size_t i = 0; i < negative.scratches.size(); ++i)
        check(geometry(negative.scratches[i], only_scratches.scratches[i]) &&
              negative.scratches[i].strength == only_scratches.scratches[i].strength,
              "dust switch does not move scratches");
    check(different_response, "stock treatment is not a no-op");
    check(!geometry(negative.dust.front(), next.dust.front()), "regenerate redistributes dust");
    check(!geometry(negative.scratches.front(), next.scratches.front()),
          "regenerate redistributes scratches");

    // Compare actual gate sizes at one output resolution. The chosen
    // format is stable for an edit and must not be inferred from its crop.
    constexpr Gate small{5.8f, 5.8f / 1.5f}, medium{56.f, 56.f / 1.5f};
    const auto super8 = make_layout(small, both, Response::colour_negative, Format::super8);
    const auto larger = make_layout(medium, both, Response::colour_negative, Format::medium);
    check(super8.dust.size() > negative.dust.size() && negative.dust.size() > larger.dust.size(),
          "smaller format has more specks for this aesthetic preset");
    check(std::abs(super8.dust.front().x / small.width_mm -
                   negative.dust.front().x / gate.width_mm) > 1e-5f,
          "changing format gives a distinct layout even with the same seed");
    float max_short = 0.f;
    bool found_gap = false, found_empty = false;
    for (uint32_t seed = 0; seed < 256; ++seed) {
        const auto l = make_layout(gate, {false, true, seed}, Response::colour_negative);
        found_empty |= l.scratches.empty();
        for (size_t i = 0; i < l.scratches.size(); ++i) {
            const auto& m = l.scratches[i];
            max_short = std::max(max_short, m.span);
            if (i > 0) {
                const auto& previous = l.scratches[i-1];
                found_gap |= std::abs(m.x - previous.x) < .09f &&
                             m.y > previous.y + previous.span &&
                             m.y - (previous.y + previous.span) < .7f;
            }
        }
    }
    check(max_short > 2.f && max_short <= 4.6f + 1e-6f && max_short / gate.height_mm < .2f,
          "35 mm reference preset avoids frame-long scratches");
    check(found_empty && found_gap, "not every 35 mm frame is scratched; gaps are possible");

    const Raster frame{0, 0, 36, 24, 288, 192};
    const Raster crop{5, 3, 20, 17, 120, 112};
    for (uint32_t y = 0; y < crop.height; ++y)
        for (uint32_t x = 0; x < crop.width; ++x)
            check(same(sample(negative, crop, x, y), sample(negative, frame, 40 + x, 24 + y)),
                  "same physical crop, no re-seeding or rescaling");

    const Raster clockwise{5, 3, 20, 17, 112, 120, 1};
    const Raster half_turn{5, 3, 20, 17, 120, 112, 2};
    const Raster counterclockwise{5, 3, 20, 17, 112, 120, 3};
    for (uint32_t y = 0; y < crop.height; ++y)
        for (uint32_t x = 0; x < crop.width; ++x) {
            const auto pixel = sample(negative, crop, x, y);
            check(same(pixel, sample(negative, clockwise, 111 - y, x)) &&
                  same(pixel, sample(negative, half_turn, 119 - x, 111 - y)) &&
                  same(pixel, sample(negative, counterclockwise, y, 119 - x)),
                  "rotating after crop moves the damage with the picture");
        }

    std::vector<Coverage> whole;
    for (uint32_t y = 0; y < frame.height; ++y)
        for (uint32_t x = 0; x < frame.width; ++x)
            whole.push_back(sample(negative, frame, x, y));
    for (const uint32_t rows : {1u, 37u, 79u})
        for (uint32_t row = 0; row < frame.height; row += rows)
            for (uint32_t y = row; y < std::min(row + rows, frame.height); ++y)
                for (uint32_t x = 0; x < frame.width; ++x)
                    check(same(whole[y * frame.width + x], sample(negative, frame, x, y)),
                          "strip uses absolute coordinates");

    // Center just between preview pixels. A nearest-point sampler would miss
    // the dust entirely. At 4x output, the same mark has wider pixel support.
    const Layout dot{{{.5f, .5f, .036f, .036f, .2f, 0.f}}, {}};
    const Layout line{{}, {{.5f, .2f, .019f, .6f, -.17f, 0.f}}};
    for (const auto* l : {&dot, &line}) {
        unsigned lo = 0, hi = 0;
        for (uint32_t y = 0; y < 16; ++y)
            for (uint32_t x = 0; x < 16; ++x) {
                const auto low = sample(*l, {0,0,1,1,16,16}, x,y);
                float high = 0.f;
                for (uint32_t j = 0; j < 4; ++j)
                    for (uint32_t i = 0; i < 4; ++i) {
                        const auto c = sample(*l, {0,0,1,1,64,64}, x*4+i, y*4+j);
                        high += c.light + c.dark;
                        hi += c.light + c.dark > 0.f;
                    }
                check(std::abs(high / 16.f - (low.light + low.dark)) < 2e-6f,
                      "direct rasterization preserves subpixel coverage across sizes");
                lo += low.light + low.dark > 0.f;
            }
        check(lo > 0 && hi > lo, "not lost at preview scale, clearer pixel support at export");
    }
    const auto organic = [&](Options options, Response response = Response::colour_negative) {
        return make_layout(gate, options, response, Format::still35, Shape::organic35);
    };
    const auto shaped = organic(both), again = organic(both);
    const auto shaped_dust = organic({true, false, 27});
    const auto shaped_scratches = organic({false, true, 27});
    const auto shaped_reversal = organic(both, Response::reversal);
    check(shaped.shape == Shape::organic35 && !shaped.scratches.empty(), "organic comparator exists");
    check(make_layout(small, both, Response::colour_negative, Format::super8,
                      Shape::organic35).shape == Shape::legacy, "experiment is limited to still 35 mm");
    check(shaped.dust.size() == shaped_dust.dust.size() &&
          shaped.scratches.size() == shaped_scratches.scratches.size(), "organic layers remain independent");
    for (size_t i = 0; i < shaped.dust.size(); ++i)
        check(geometry(shaped.dust[i], shaped_dust.dust[i]) &&
              shaped.dust[i].shape_seed == shaped_reversal.dust[i].shape_seed &&
              geometry(shaped.dust[i], negative.dust[i]), "matched dust anchors, independent response");
    bool changed = false;
    for (uint32_t y = 0; y < crop.height; ++y)
        for (uint32_t x = 0; x < crop.width; ++x) {
            const auto a = sample(shaped, crop, x, y);
            check(same(a, sample(again, crop, x, y)) &&
                  same(a, sample(shaped, frame, 40+x, 24+y)) &&
                  same(a, sample(shaped, clockwise, 111-y, x)), "organic seed/crop/turn stability");
            changed |= !same(a, sample(negative, crop, x, y));
        }
    check(changed, "organic shape actually changes coverage");
    for (uint32_t seed = 0; seed < 1024; ++seed)
        for (const auto& m : organic({false, true, seed}).scratches)
            check(m.span > 0.f && m.span <= 2.44f && m.x + m.span <= 36.00001f,
                  "short horizontal scratches remain in the film gate");
    const Layout fine{{}, {{.2f, .5f, .017f, .6f, -.17f, .012f, 77u}}, Shape::organic35};
    float a_total = 0.f, b_total = 0.f;
    for (uint32_t y = 0; y < 64; ++y)
        for (uint32_t x = 0; x < 64; ++x)
            b_total += sample(fine, {0,0,1,1,64,64}, x,y).dark / 16.f;
    for (uint32_t y = 0; y < 16; ++y)
        for (uint32_t x = 0; x < 16; ++x)
            a_total += sample(fine, {0,0,1,1,16,16}, x,y).dark;
    check(a_total > 0.f && std::abs(a_total-b_total)/b_total < .02f,
          "organic subpixel scratch keeps integrated coverage within 2% at 4x");
    std::cout << "PASS: film damage geometry, seed isolation, stock response, crop, strips, "
                 "4x direct rasterization (legacy and organic), and HDR identity\n";
}
