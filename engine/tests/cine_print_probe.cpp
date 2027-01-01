// Development-only, uniform patches. Uses the engine's setup code and
// default colour-negative DIR response. No Metal, spatial effects or post.
#include <cstdio>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include "curves.hpp"
#include "printing.hpp"
#include "print_balance_solver.hpp"

namespace {
using namespace spk;
using namespace print_balance;
using RGB = std::array<double, 3>;

RGB develop(const Vec& axis, const Vec& curves, RGB log_e) {
    RGB density{};
    Vec channel(axis.size());
    for (int c = 0; c < 3; ++c) {
        for (size_t i = 0; i < axis.size(); ++i) channel[i] = curves[3*i+c];
        density[c] = interp(log_e[c], axis.data(), channel.data(), axis.size());
    }
    return density;
}

RGB integrate(const SpectralConstants& sc, RGB dyes) {
    RGB exposure{};
    for (size_t i = 0; i < sc.base_density.size(); ++i) {
        double d = sc.base_density[i];
        for (int c = 0; c < 3; ++c) d += dyes[c] * sc.channel_density[3*i+c];
        const double light = std::pow(10., -d);
        for (int c = 0; c < 3; ++c) exposure[c] += light * sc.illum_x_sens[3*i+c];
    }
    return exposure;
}

void require(bool ok, const std::string& what) {
    if (!ok) throw std::runtime_error(what);
}

void probe(const std::string& res, const Json& filters, const Colour& colour, const Blob& blob,
           const std::string& film, const std::string& paper, Vec& lut, size_t& side) {
    Params p;
    std::string error;
    require(init_params(res, film, paper, filters, p, error), error);
    const auto& f = p.film;
    const auto& d = p.print.data;
    auto& e = p.enlarger;
    require(f.info.stage == "filming" && !f.info.is_positive()
            && p.print.info.stage == "printing" && p.print.info.support == "film"
            && p.print.info.use == "cine" && p.print.info.viewing_illuminant == "K75P"
            && p.film_stock == film && p.print_stock == paper, "stock or stage mismatch");
    const auto& db = filters.at(paper).at("TH-KG3");
    const auto& pack = db.at(film).items();
    require(pack.size() == 3 && e.c_filter_neutral == 0 && e.m_filter_neutral == pack[1].as_double()
            && e.y_filter_neutral == pack[2].as_double(), "missing neutral pack");
    if (lut.empty()) {
        Vec sens;
        require(film_sensitivity(colour, blob, f, p.camera, sens, error), error);
        require(build_tc_lut(colour, blob, f, p.settings, p.io.input_gamut_compress, sens, lut, side, error), error);
    }
    // Negs #557 normalization uses the reference profile's midscale spectrum,
    // not the photographed grey used to solve an individual filter pack.
    if (film == "kodak_vision3_250d" && paper.ends_with("_negs")) {
        Vec light, filters_cc, lamp;
        const double cc[] = {0, 50, 50};
        require(standard_illuminant(colour, blob, "TH-KG3", light, error), error);
        custom_dichroic_filters(colour.wavelengths(), filters_cc);
        color_enlarger(light, filters_cc, cc, lamp);
        RGB raw{};
        for (size_t i = 0; i < lamp.size(); ++i)
            for (int c = 0; c < 3; ++c) {
                const double x = d.log_sensitivity[3*i+c] - f.data.midscale_neutral_density.at(i);
                if (std::isfinite(x)) raw[c] += lamp[i] * std::pow(10., x);
            }
        for (double x : raw) require(std::abs(x-1) < 1e-4, "reference exposure " + std::to_string(x));
    }

    Mat3 camera, scan;
    require(tc_b_matrix(colour, blob, "sRGB", f.info.reference_illuminant, camera, error), error);
    double matrix[9];
    dir_couplers_matrix(p.film_render.dir_couplers, matrix);
    const auto sat = dir_saturation(f, p.film_render.dir_couplers);
    Vec before, curves, view;
    density_curves_before_dir_couplers(f.normalized_curves, f.data.log_exposure, matrix, false, sat, before);
    require(print_curves_morph(d.log_exposure, d.model, p.print_render.density_curves_morph, false, curves, error), error);
    require(standard_illuminant(colour, blob, p.print.info.viewing_illuminant, view, error), error);
    const auto& cmfs = colour.cmfs_1931_2deg();
    double xy[2], norm = 0;
    illuminant_to_xy(colour, view, xy);
    require(colour.matrix_XYZ_to_RGB("sRGB", xy, "CAT02", scan, error), error);
    for (size_t i = 0; i < view.size(); ++i) norm += view[i] * cmfs[3*i+1];
    SpectralConstants sc;
    prepare_spectral_constants(d.channel_density, d.base_density, view, cmfs, norm, sc);
    auto negative = [&](RGB input) {
        double xyz[3], tc[2];
        camera.apply(input.data(), xyz);
        const double b = xyz[0]+xyz[1]+xyz[2];
        const double chroma[] = {xyz[0]/b, xyz[1]/b};
        tri2quad(chroma, tc);
        RGB log_e;
        lut2d_cubic_host(lut, side, tc, log_e.data());
        for (auto& x : log_e) x = std::log10(b*x + 1e-10);
        auto dyes = develop(f.data.log_exposure, f.normalized_curves, log_e);
        if (f.info.is_monochrome()) return dyes;
        for (int c = 0; c < 3; ++c)
            for (int j = 0; j < 3; ++j) log_e[c] -= sat.apply(j, dyes[j]) * matrix[3*j+c];
        return develop(f.data.log_exposure, before, log_e);
    };
    auto print_patch = [&](const PrintConstants& pc, RGB scene) {
        auto raw = integrate(pc.spectral, negative(scene));
        for (int c = 0; c < 3; ++c) raw[c] = std::log10(raw[c] * pc.gain[c] + 1e-10);
        auto xyz = integrate(sc, develop(d.log_exposure, curves, raw));
        RGB rgb;
        scan.apply(xyz.data(), rgb.data());
        for (double x : rgb) require(std::isfinite(x), "non-finite patch");
        return rgb;
    };
    const auto measure = [&](Pair shift, Ramp& ramp, bool holdout = false) {
        e.m_filter_shift = shift[0];
        e.y_filter_shift = shift[1];
        PrintConstants pc;
        require(print_constants(colour, blob, p, lut, side, pc, error), error);
        double last = 0;
        for (size_t i = 0; i < ramp.size(); ++i) {
            const double grey = (holdout ? kHoldoutRamp : kRamp)[i];
            const auto rgb = print_patch(pc, {grey, grey, grey});
            require(rgb[1] > last, "non-increasing or invalid grey ramp");
            last = rgb[1];
            ramp[i] = {rgb[0]/rgb[1]-1, rgb[2]/rgb[1]-1};
            require(std::isfinite(length(ramp[i])), "non-finite grey");
        }
        return true;
    };
    SolveResult r;
    require(solve(measure, {-50, -50}, {50, 50}, r) && length(r.after[kMid]) < 1e-5, "failed solve");
    Ramp held_before, held_after;
    measure({}, held_before, true);
    measure(r.shifts, held_after, true);
    // Record the loaded pack (before the trial solve) for cross-stock regression.
    e.m_filter_shift = e.y_filter_shift = 0;
    PrintConstants pc;
    require(print_constants(colour, blob, p, lut, side, pc, error), error);
    const auto warm = print_patch(pc, {.184, .09936, .0552});
    std::printf("%s %s %.5f %.5f %.7f %.7f %.7f %.7f %.7f %.7f %.6f %.6f %.6f\n", film.c_str(), paper.c_str(),
                e.m_filter_neutral+r.shifts[0], e.y_filter_neutral+r.shifts[1],
                length(r.before[kMid]), length(r.after[kMid]), ramp_error(r.before, false),
                ramp_error(r.after, false), ramp_error(held_before, true), ramp_error(held_after, true),
                warm[0], warm[1], warm[2]);
}
}  // namespace

int main(int argc, char** argv) {
    if (argc < 3) return 2;
    const std::string res = argv[1];
    std::string error;
    spk::Blob blob;
    spk::Colour colour;
    spk::Json filters;
    std::ifstream in(res + "/neutral_print_filters.json");
    std::ostringstream text;
    text << in.rdbuf();
    require(spk::Json::parse(text.str(), filters, error) && blob.open(res + "/spektrafilm_constants.bin", error)
            && colour.init(blob, error), error);
    spk::Params legacy;
    require(spk::init_params(res, "kodak_tri_x_400_experimental", "silverphase_neutral_bw_print_experimental",
                             filters, legacy, error), error);
    require(legacy.film_stock == "kodak_tri_x_400" && legacy.print_stock == "ilford_multigrade_iv_rc",
            "legacy recipe migration failed");
    for (int i = 2; i < argc; ++i) {
        spk::Vec lut;
        size_t side = 0;
        for (const auto& [paper, _] : filters.fields()) {
            const bool control = paper == "kodak_2383" && filters.at(paper).at("TH-KG3").has(argv[i]);
            if (!paper.ends_with("_negs") && !control) continue;
            try {
                probe(res, filters, colour, blob, argv[i], paper, lut, side);
            } catch (const std::exception& exc) {
                std::fprintf(stderr, "%s / %s: %s\n", argv[i], paper.c_str(), exc.what());
                return 1;
            }
        }
    }
}
