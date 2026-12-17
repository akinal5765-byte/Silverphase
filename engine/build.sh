#!/bin/bash
# build.sh -- the C++ render engine, its Metal library, and the test drivers.
#
#   engine/build.sh            everything
#   engine/build.sh lib        the static library + the metallib
#   engine/build.sh dylib      the shared library the ctypes parity harness loads
#   engine/build.sh tests      the setup/schema and print-calibration drivers
#   engine/build.sh metallib   just the kernels
#   engine/build.sh virtual-scan  isolated research dylib + resources; never staged into the app
#   engine/build.sh virtual-negative-probe  test-only exact density tap
#   engine/build.sh virtual-warm-highlight-test  opt-in ProPhoto research dylib
#   engine/build.sh virtual-warm-floor-test  isolated weakest-channel RAW holdout variant
#
# bash, and arrays throughout, because the repository path contains a space
# ("Summer 2026") and every unquoted expansion of a path list is a build that
# works on the author's other checkout and not on this one.
#
# Two flags below are load-bearing and must not be dropped (RFC-014 §5.1 trap 1):
#
#   -fmetal-math-mode=safe
#   -fmetal-math-fp32-functions=precise
#
# Metal's offline compiler defaults to fast math, and `MTLCompileOptions`
# defaults to `MathModeFast` (measured on Xcode 26.6: `mathMode` reads 2).
# MLX -- the reference the kernels were held to float32 epsilon against --
# compiles `MathModeSafe`. Under fast math `exp` and fma contraction drift by
# up to 1.1e-5, which is past the float32 bar and silent.
#
# Setting them here is necessary but not sufficient, because a build flag is
# exactly the kind of guard that stops being checked. `spk_math_probe` in
# `shaders/probe.metal` computes `a*b - a*b`, which is *zero* under fast math
# and the fma error term under safe math, and `spk_engine_create` asserts it.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out="$here/build"
resources="$here/resources"
mkdir -p "$out"

CXX=${CXX:-clang++}
cxxflags=(-std=c++20 -O2 -Wall -Wextra)
includes=(-I"$here/include" -I"$here/src" -I"$here/src/core" -I"$here/third_party/metal-cpp")
frameworks=(-framework Metal -framework Foundation -framework QuartzCore -framework Accelerate -framework CoreText -framework CoreGraphics)
math_flags=(-fmetal-math-mode=safe -fmetal-math-fp32-functions=precise)
# The app's floor is macOS 15 (LSMinimumSystemVersion, MACOSX_DEPLOYMENT_TARGET
# in gen-project.py). Without this the metal compiler targets the *host* OS, and
# a metallib stamped for a newer macOS than the user's does not load -- the app
# opens and cannot render. `check_metallib_target` below fails the build if the
# stamp drifts.
MACOS_MIN=15.0
target_flags=(-mmacos-version-min="$MACOS_MIN")

sources=()
collect_sources() {
  sources=()
  local f
  # nullglob, so a directory that does not exist yet (src/gpu before the GPU
  # layer landed) contributes nothing rather than contributing the literal
  # pattern -- and so the `-f` test that would otherwise trip `set -e` on the
  # loop's last iteration is not needed at all.
  shopt -s nullglob
  for f in "$here"/src/core/*.cpp "$here"/src/gpu/*.cpp "$here"/src/pipeline/*.cpp; do
    sources+=("$f")
  done
  shopt -u nullglob
  if [[ ${#sources[@]} -eq 0 ]]; then
    echo "build.sh: no C++ sources found under $here/src" >&2
    exit 1
  fi
}

# **The metallib build is byte-reproducible**, checked 2026-09-20 by the peer
# session building the same sources three times: `014600ec...` each time. That
# makes a hash a valid provenance check — "does this artifact match that tag"
# is answerable rather than inferable, and a bundle built from a tree that has
# moved since its commit can be shown to be one. Worth keeping: the build does
# not stamp a UUID or a timestamp, and this comment is the only record of it.
check_metallib_target() {
  local major
  major=$(xcrun -sdk macosx metal-readobj --file-headers "$1" | awk '/PlatformMajor:/ {print $2; exit}')
  if [[ "$major" != "${MACOS_MIN%%.*}" ]]; then
    echo "build.sh: $1 targets macOS $major, not $MACOS_MIN -- it would not load on older Macs" >&2
    exit 1
  fi
}

build_metallib() {
  local airs=() m air
  shopt -s nullglob
  for m in "$here"/src/shaders/*.metal; do
    air="$out/$(basename "$m" .metal).air"
    xcrun -sdk macosx metal "${math_flags[@]}" "${target_flags[@]}" -Werror -c "$m" -o "$air"
    airs+=("$air")
  done
  shopt -u nullglob
  if [[ ${#airs[@]} -eq 0 ]]; then echo "no shaders yet"; return 0; fi
  xcrun -sdk macosx metallib "${airs[@]}" -o "$out/spektrafilm.metallib"
  check_metallib_target "$out/spektrafilm.metallib"
  cp "$out/spektrafilm.metallib" "$resources/spektrafilm.metallib"
  echo "metallib   -> $resources/spektrafilm.metallib"
}

objects=()
build_objects() {
  collect_sources
  objects=()
  local src obj
  for src in "${sources[@]}"; do
    obj="$out/$(basename "$src" .cpp).o"
    "$CXX" "${cxxflags[@]}" "${includes[@]}" -c "$src" -o "$obj"
    objects+=("$obj")
  done
}

build_lib() {
  build_objects
  ar rcs "$out/libspektrafilm_engine.a" "${objects[@]}"
  echo "static lib -> $out/libspektrafilm_engine.a"
}

build_dylib() {
  build_objects
  "$CXX" -dynamiclib -install_name @rpath/libspektrafilm_engine.dylib \
    "${objects[@]}" "${frameworks[@]}" -o "$out/libspektrafilm_engine.dylib"
  echo "dylib      -> $out/libspektrafilm_engine.dylib"
}

build_tests() {
  collect_sources
  local driver
  for driver in dump_setup dump_json gpu_smoke print_balance film_reference; do
    [[ -f "$here/tests/$driver.cpp" ]] || continue
    "$CXX" "${cxxflags[@]}" "${includes[@]}" -I"$here/tests" \
      "$here/tests/$driver.cpp" "${sources[@]}" "${frameworks[@]}" -o "$out/$driver"
    echo "driver     -> $out/$driver"
  done
}

# Sync the baked resources into the app's own Resources folder, which
# `Tools/gen-project.py` already ships as a folder reference -- so the engine's
# constants, profiles and metallib end up in the bundle without the project
# generator having to know about any of them.
#
# The metallib is copied rather than compiled by Xcode on purpose. The app
# target sets `MTL_FAST_MATH = YES` for its own canvas shader, and inheriting
# that for the engine's kernels is exactly RFC-014 §5.1 trap 1. Building it
# here keeps the math flags in one place, next to the reason for them.
bundle_resources() {
  local app="$here/../modern_UI/Spektrafilm/Spektrafilm/Resources/engine"
  if [[ ! -f "$here/resources/spektrafilm_constants.bin" ]]; then
    # `engine/resources/` is *tracked* in this repository, so this means the
    # checkout is damaged -- not that anything needs baking. Re-baking needs the
    # Python reference tree, which is deliberately not here; see README,
    # "Rebaking the engine resources".
    echo "build.sh: engine/resources is missing, and it is a tracked directory." >&2
    echo "    Restore it:  git checkout -- engine/resources" >&2
    exit 1
  fi
  mkdir -p "$app"
  rsync -a --delete "$here/resources/" "$app/"
  cp "$here/resources_product/profiles/"*.json "$app/profiles/"
  cp "$here/resources_product/paper_grades.json" "$app/paper_grades.json"
  cp "$here/resources_product/NOTICE.md" "$app/PRODUCT_PROFILES_NOTICE.md"
  cp "$here/resources_product/UPSTREAM.json" "$app/PRODUCT_PROFILES_UPSTREAM.json"
  cp "$here/resources_product/CINESTILL_NOTICE.md" "$app/CINESTILL_NOTICE.md"

  python3 "$here/../tools/stage-local-materials.py" "$(dirname "$app")"

  local size
  size=$(du -sh "$app" | cut -f1)
  echo "bundle     -> $app ($size)"
}

case "${1:-all}" in
  virtual-warm-highlight-test|virtual-warm-floor-test)
    out="$out/$1"
    resources="$out/resources"
    mkdir -p "$resources"
    rsync -a --delete --exclude=spektrafilm.metallib "$here/resources/" "$resources/"
    cxxflags+=(-DSILVERPHASE_VIRTUAL_SCAN_STUDY=1 -DSILVERPHASE_LOCAL_WARM_HIGHLIGHT_TEST=1)
    math_flags+=(-DSILVERPHASE_VIRTUAL_SCAN_STUDY=1 -DSILVERPHASE_LOCAL_WARM_HIGHLIGHT_TEST=1 -fmodules-cache-path="$out/modules")
    if [[ "$1" == virtual-warm-floor-test ]]; then
      math_flags+=(-DSILVERPHASE_RESEARCH_WEAK_CHANNEL_FLOOR=1)
    fi
    build_metallib; build_dylib ;;
  virtual-negative-probe)
    out="$out/virtual-negative-probe"
    resources="$out/resources"
    mkdir -p "$resources"
    rsync -a --delete --exclude=spektrafilm.metallib "$here/resources/" "$resources/"
    cxxflags+=(-DSILVERPHASE_VIRTUAL_SCAN_STUDY=1 -DSILVERPHASE_VIRTUAL_NEGATIVE_PROBE=1)
    math_flags+=(-DSILVERPHASE_VIRTUAL_SCAN_STUDY=1 -DSILVERPHASE_VIRTUAL_NEGATIVE_PROBE=1
                 -fmodules-cache-path="$out/modules")
    build_metallib
    build_objects
    "$CXX" "${cxxflags[@]}" "${includes[@]}" -dynamiclib "$here/tests/virtual_negative_probe.cpp"       "${objects[@]}" "${frameworks[@]}" -o "$out/libvirtual_negative_probe.dylib"
    echo "probe      -> $out/libvirtual_negative_probe.dylib" ;;
  virtual-scan)
    out="$out/virtual-scan"
    resources="$out/resources"
    mkdir -p "$resources"
    rsync -a --delete --exclude=spektrafilm.metallib "$here/resources/" "$resources/"
    cxxflags+=(-DSILVERPHASE_VIRTUAL_SCAN_STUDY=1)
    math_flags+=(-DSILVERPHASE_VIRTUAL_SCAN_STUDY=1)
    build_metallib; build_dylib ;;
  metallib) build_metallib ;;
  lib)      build_metallib; build_lib ;;
  dylib)    build_metallib; build_dylib ;;
  tests)    build_tests ;;
  bundle)   build_metallib; bundle_resources ;;
  all)      build_metallib; build_lib; build_dylib; build_tests; bundle_resources ;;
  *) echo "usage: build.sh [all|lib|dylib|tests|metallib|bundle|virtual-scan|virtual-negative-probe|virtual-warm-highlight-test|virtual-warm-floor-test]" >&2; exit 2 ;;
esac
