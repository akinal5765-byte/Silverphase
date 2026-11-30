#include "gpu.hpp"
#include <Foundation/Foundation.hpp>
#include <cstdio>
#include <memory>
#include <string>
using namespace spk::gpu;

int main(int argc, char** argv) {
    if (argc != 3) return 2;
    std::string error;
    auto* outer = NS::AutoreleasePool::alloc()->init();
    std::unique_ptr<Gpu> gpu(Gpu::create_metal(nullptr, argv[1], error));
    if (!gpu) { std::fprintf(stderr, "%s\n", error.c_str()); return 2; }
    auto* pool = NS::AutoreleasePool::alloc()->init();
    gpu->begin_frame();
    const float input = 2.0f, marker = 99.0f;
    auto src = gpu->upload(&input, sizeof input, error);
    auto dst = gpu->upload(&marker, sizeof marker, error);
    if (!src || !dst) return 3;
    if (!gpu->dispatch("spk_math_probe", {Arg::buf(src), Arg::buf(dst)}, 1, error)) return 4;
    if (gpu->dispatch("spk_math_probe", {Arg::buf(src), Arg{}}, 1, error)) return 5;
    if (std::string(argv[2]) == "close") {
        src = {}; dst = {};
        gpu.reset();
        pool->release();
    } else {
        gpu->end_frame();
        pool->release();  // canceled render's caller exits its autorelease scope
        if (!gpu->check_math_mode(error)) { std::fprintf(stderr, "%s\n", error.c_str()); return 6; }
        if (*static_cast<const float*>(gpu->contents(dst.get())) != marker) return 7;
        src = {}; dst = {};
        gpu.reset();
    }
    outer->release();
    std::puts("PASS: incomplete batch discarded, no Metal abort");
}
