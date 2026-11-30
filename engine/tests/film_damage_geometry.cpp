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
    std::cout << "PASS: film damage geometry, seed isolation, stock response, crop, strips, "
                 "4x direct rasterization, and HDR identity\n";
}
