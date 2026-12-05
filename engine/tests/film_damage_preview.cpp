// Offline proof only: stdin/stdout is headerless RGB8, with dimensions given by argv.
#include "../src/pipeline/film_damage.hpp"
#include <array>
#include <cstdio>
#include <cstdlib>
#include <string_view>

int main(int argc, char** argv) {
    using namespace spk::film_damage;
    if (argc != 5) return 2;
    const auto w = std::strtoul(argv[1], nullptr, 10);
    const auto h = std::strtoul(argv[2], nullptr, 10);
    if (!w || !h || w > 16384 || h > 16384) return 2;
    const auto seed = uint32_t(std::strtoul(argv[3], nullptr, 10));
    const std::string_view style(argv[4]);
    if (style != "legacy" && style != "organic35") return 2;
    const auto mode = style == "legacy" ? Shape::legacy : Shape::organic35;
    const Gate gate{36.f, 24.f};
    const Raster raster{0.f, 0.f, gate.width_mm, gate.height_mm, uint32_t(w), uint32_t(h)};
    const auto layout = make_layout(gate, {true, true, seed}, Response::colour_negative,
                                    Format::still35, mode);
    std::array<float, 256> eotf{};
    for (size_t i = 0; i < eotf.size(); ++i) {
        const float s = float(i) / 255.f;
        eotf[i] = s <= .04045f ? s / 12.92f : std::pow((s + .055f) / 1.055f, 2.4f);
    }
    std::vector<unsigned char> row(w * 3);
    for (uint32_t y = 0; y < h; ++y) {
        if (std::fread(row.data(), 1, row.size(), stdin) != row.size()) return 3;
        for (uint32_t x = 0; x < w; ++x) {
            const auto c = sample(layout, raster, x, y);
            if (c.dark == 0.f && c.light == 0.f) continue;
            for (int k = 0; k < 3; ++k) {
                auto& pixel = row[3*x + k];
                const float l = std::clamp(composite(eotf[pixel], c), 0.f, 1.f);
                const float s = l <= .0031308f ? 12.92f*l : 1.055f*std::pow(l, 1.f/2.4f)-.055f;
                pixel = static_cast<unsigned char>(std::lround(s * 255.f));
            }
        }
        if (std::fwrite(row.data(), 1, row.size(), stdout) != row.size()) return 3;
    }
    return std::fflush(stdout) == 0 ? 0 : 3;
}
