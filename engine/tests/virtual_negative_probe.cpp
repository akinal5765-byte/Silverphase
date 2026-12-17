// Test-only access to the exact Metal developed-negative plane. Not linked
// into a shipping target, and no replacement renderer/quantized RGBA tap.
#include "pipeline/pipeline.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <exception>
#include <memory>
#include <stdexcept>

namespace {
using namespace spk;
thread_local std::string failure;

void require(bool ok, const std::string& error) {
    if (!ok) throw std::runtime_error(error);
}

struct Frame {
    gpu::Gpu& device;
    explicit Frame(gpu::Gpu& g) : device(g) { device.begin_frame(); }
    ~Frame() { device.end_frame(); }
};

struct Forward {
    Blob blob;
    Colour colour;
    std::unique_ptr<gpu::Gpu> gpu;
    SetupCache cache;
    std::unique_ptr<Pipeline> pipe;

    Forward(const std::string& resources, const std::string& stock, const std::string& space) {
        std::string error;
        require(blob.open(resources + "/spektrafilm_constants.bin", error), error);
        require(colour.init(blob, error), error);
        gpu.reset(gpu::Gpu::create_metal(nullptr, resources + "/spektrafilm.metallib", error));
        require(bool(gpu), error);
        require(gpu->check_math_mode(error), error);

        Params p;
        require(init_params(resources, stock, "kodak_supra_endura", Json{}, p, error), error);
        // Specify the stock's standard pointwise development. No print ever
        // runs. We disable spatial mixing explicitly rather than estimating
        // from the middle pixels of a chart full of neighbouring colours.
        p.io.input_color_space = space;
        p.io.input_cctf_decoding = false;
        p.io.output_gamut_compress.algorithm = "off";
        p.io.output_color_space = "sRGB";
        p.io.output_cctf_encoding = false;
        p.scanner.lens_blur = 0;
        p.scanner.unsharp_mask[0] = 0;
        p.scanner.unsharp_mask[1] = 0;
        p.camera.auto_exposure = false;
        p.camera.lens_blur_um = 0;
        p.film_render.halation.active = false;
        p.film_render.halation.headroom_ev = 0;
        p.film_render.halation.boost_ev = 0;
        p.film_render.grain.active = false;
        p.film_render.dir_couplers.active = !p.film.info.is_monochrome();
        p.film_render.dir_couplers.diffusion_size_um = 0;
        p.film_render.dir_couplers.diffusion_tail_um = 0;
        p.film_render.dir_couplers.diffusion_tail_weight = 0;
        p.io.digital_scan = true;  // setup the actual #108 readout, without paper

        pipe = std::make_unique<Pipeline>(gpu.get(), &colour, &blob, &cache);
        require(pipe->build(p, error), error);
    }

    void evaluate(const float* source, uint32_t n, float* dest, bool readout) {
        std::string error;
        Frame frame(*gpu);
        const size_t bytes = size_t(n) * 3 * sizeof(float);
        Image input{gpu->upload(source, bytes, error), 1, n, 3};
        Image negative;
        require(input.valid(), error);
        pipe->set_source_long_edge(n, n);
        if (readout) require(pipe->run_print(input, negative, nullptr, error), error);
        else require(pipe->run_film(input, negative, nullptr, error), error);
        require(negative.elements() == size_t(n) * 3, "Unexpected diagnostic plane shape");
        require(gpu->flush(error), error);
        const auto* raw = static_cast<const float*>(gpu->contents(negative.buf.get()));
        require(raw, "Cannot read diagnostic plane");
        for (size_t i = 0; i < negative.elements(); ++i) {
            require(std::isfinite(raw[i]), "Nonfinite diagnostic value");
            dest[i] = raw[i];
        }
    }
};
} // namespace

// The Python harness drives tiny synthetic arrays with this private interface.
extern "C" const char* vn_probe_error() {
    return failure.c_str();
}

extern "C" void* vn_probe_open(const char* resources, const char* stock, const char* space) try {
    return new Forward(resources, stock, space);
} catch (const std::exception& error) {
    failure = error.what();
    return nullptr;
}

extern "C" void vn_probe_close(void* p) {
    delete static_cast<Forward*>(p);
}

extern "C" bool vn_probe_plane(void* p, const float* source, uint32_t n, float* dest, bool readout) try {
    require(p && source && dest && n && n <= 8192, "Invalid diagnostic batch");
    static_cast<Forward*>(p)->evaluate(source, n, dest, readout);
    return true;
} catch (const std::exception& error) {
    failure = error.what();
    return false;
}
