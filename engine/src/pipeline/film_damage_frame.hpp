#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <optional>

namespace spk::film_damage {

// Native boundary for #71. The film/overscan pipeline already resolves the
// effective physical size; the damage stage must not use a second preset table
// or reinterpret host-side custom units. This file does not run the stage.
enum class DamageFeed : uint8_t { unknown, along_x, along_y };
enum class DamageOutput : uint8_t { positive, negative, digital_intermediate };

struct DamageSettings {
    bool dust = false;
    bool scratches = false;
    uint32_t seed = 0;
    DamageFeed feed = DamageFeed::unknown; // in the upright, unedited gate
};

struct DamagePlan {
    bool dust;
    bool scratches;
    uint32_t seed;
    DamageFeed feed;
    constexpr bool active() const { return dust || scratches; }
};

constexpr DamagePlan damage_plan(DamageSettings settings, DamageOutput output) {
    const bool positive = output == DamageOutput::positive;
    const bool scratches = positive && settings.scratches &&
        (settings.feed == DamageFeed::along_x || settings.feed == DamageFeed::along_y);
    return {positive && settings.dust, scratches, settings.seed,
            scratches ? settings.feed : DamageFeed::unknown};
}

struct ResolvedFilmMM { double width, height; };
struct DamagePixels { uint32_t width, height; };
struct DamageWindowMM { double x0, y0, x1, y1; };
struct DamageWindowPixels { uint32_t x0, y0, x1, y1; }; // half-open
struct DamageRaster {
    ResolvedFilmMM gate;
    DamageWindowMM visible;   // in the same underlying frame, before rotation
    DamagePixels target;      // actual picture raster, excluding rebates/border
    uint8_t turns = 0;        // clockwise quarter-turns
    bool mirror = false;      // horizontal mirror after rotation
};

inline bool valid_film(ResolvedFilmMM film) {
    if (!std::isfinite(film.width) || !std::isfinite(film.height) ||
        film.width <= 0. || film.height <= 0.) return false;
    const double long_mm = std::max(film.width, film.height);
    return long_mm >= 4. && long_mm <= 200.;
}

// No crop, export tier, or selected film label enters this calculation.
// Prefer the exact ordered picture-gate dimensions when overscan is active.
// Otherwise the uncropped film/render pipeline supplies its effective long
// edge in mm and the corresponding image aspect (after any host recalculation).
inline std::optional<ResolvedFilmMM> resolve_damage_film(
    std::optional<ResolvedFilmMM> active_picture_gate_mm,
    double effective_long_mm, double scale_frame_width_over_height) {
    if (active_picture_gate_mm) {
        if (!valid_film(*active_picture_gate_mm)) return std::nullopt;
        return active_picture_gate_mm;
    }
    if (!std::isfinite(scale_frame_width_over_height) ||
        scale_frame_width_over_height <= 0. ||
        !std::isfinite(effective_long_mm)) return std::nullopt;
    const double a = scale_frame_width_over_height;
    const ResolvedFilmMM film = a >= 1.
        ? ResolvedFilmMM{effective_long_mm, effective_long_mm / a}
        : ResolvedFilmMM{effective_long_mm * a, effective_long_mm};
    return valid_film(film) ? std::optional{film} : std::nullopt;
}

// Translate an oriented output tile into millimetre bounds without creating
// a new film layout. x/y and box are in absolute (not tile-local) target
// pixels. Fine rotation uses the render pipeline's inverse transform; this
// utility covers only the exact quarter-turn/mirror cases.
inline std::optional<DamageWindowMM> damage_tile_mm(
    DamageRaster r, DamageWindowPixels rect) {
    if (!valid_film(r.gate) || r.turns > 3 ||
        rect.x0 >= rect.x1 || rect.y0 >= rect.y1 ||
        rect.x1 > r.target.width || rect.y1 > r.target.height ||
        !(r.visible.x0 >= 0. && r.visible.x1 <= r.gate.width &&
          r.visible.y0 >= 0. && r.visible.y1 <= r.gate.height &&
          r.visible.x1 > r.visible.x0 && r.visible.y1 > r.visible.y0))
        return std::nullopt;

    const uint32_t w = r.target.width;
    const uint32_t h = r.target.height;
    if (r.mirror) {
        const auto left = w - rect.x1;
        rect.x1 = w - rect.x0;
        rect.x0 = left;
    }
    DamageWindowPixels src = rect;
    switch (r.turns) {
        case 1: src = {rect.y0, w-rect.x1, rect.y1, w-rect.x0}; break;
        case 2: src = {w-rect.x1, h-rect.y1, w-rect.x0, h-rect.y0}; break;
        case 3: src = {h-rect.y1, rect.x0, h-rect.y0, rect.x1}; break;
        default: break;
    }
    const auto sw = r.turns % 2 ? h : w;
    const auto sh = r.turns % 2 ? w : h;
    const auto xl = [&](uint32_t x) {
        return x == sw ? r.visible.x1 :
            r.visible.x0 + (r.visible.x1-r.visible.x0)*(double(x)/sw);
    };
    const auto yl = [&](uint32_t y) {
        return y == sh ? r.visible.y1 :
            r.visible.y0 + (r.visible.y1-r.visible.y0)*(double(y)/sh);
    };
    return DamageWindowMM{xl(src.x0),yl(src.y0),xl(src.x1),yl(src.y1)};
}

constexpr DamageFeed display_feed(DamageFeed feed, uint8_t turns) {
    if (feed == DamageFeed::unknown || turns % 2 == 0) return feed;
    return feed == DamageFeed::along_x ? DamageFeed::along_y : DamageFeed::along_x;
}

}  // namespace spk::film_damage
