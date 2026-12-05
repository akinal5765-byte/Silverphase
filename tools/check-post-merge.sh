#!/bin/bash
# Run from a disposable checkout of a known post-merge commit; never installs.
set -euo pipefail
usage() {
    echo "Usage: $0 EXPECTED_COMMIT [OUTPUT_DIR]"
    echo "Optional: PYTHON=/path/to/python-with-numpy FILM_COLOUR_BASELINE=/path/to/built/pre-feature-checkout"
}
if [[ $# -lt 1 || $# -gt 2 ]]; then usage >&2; exit 2; fi
cd "$(dirname "$0")/.."
expected=$(git rev-parse --verify "$1^{commit}")
sha=$(git rev-parse HEAD)
[[ "$expected" == "$sha" ]] || { echo "Wrong commit: HEAD is $sha, expected $expected" >&2; exit 1; }
git diff --quiet HEAD -- || { echo "Tracked files must be clean." >&2; exit 1; }
out=${2:-$(mktemp -d "${TMPDIR:-/tmp}/silverphase-post-merge.XXXXXX")}
mkdir -p "$out"
out=$(cd "$out" && pwd)
if [[ -e "$out/result.txt" ]]; then echo "Choose a fresh output directory" >&2; exit 2; fi
printf 'INCOMPLETE %s\n' "$sha" >"$out/result.txt"
echo "Commit: $sha | results: $out"
export SILVERPHASE_LOCAL_MATERIALS=0 SILVERPHASE_NEGS_LOCAL=0
py=${PYTHON:-python3}
"$py" -c 'import numpy' || { echo "Choose a Python interpreter with NumPy via PYTHON." >&2; exit 1; }
xcodebuild -version >"$out/xcode.txt"
echo "Source and gallery checks"
{
    python3 ios/Silverphase/Tools/gen-project.py --check
    python3 ios/Silverphase/Tools/check-release-history.py
    python3 modern_UI/Spektrafilm/Tools/gen-project.py --check
    bash ios/Silverphase/Tools/check-gallery-sizing.sh
    ios/Silverphase/Tools/export-mobile-copy.sh --strict-ui-literals >"$out/catalog-inventory.json"
    python3 ios/Silverphase/Tools/check-mobile-catalog.py "$out/catalog-inventory.json"
} >"$out/source.log" 2>&1
echo "iOS device build and localization resource check (no install)"
{
    xcodebuild -project ios/Silverphase/Silverphase.xcodeproj -scheme Silverphase \
        -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
        -derivedDataPath "$out/ios" CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO build
    python3 ios/Silverphase/Tools/check-system-localization.py \
        "$out/ios/Build/Products/Debug-iphoneos/Silverphase.app"
} >"$out/ios.log" 2>&1
echo "Metal render and failure recovery tests"
{
    engine/build.sh dylib
    args=()
    if [[ -n "${FILM_COLOUR_BASELINE:-}" ]]; then args+=(--baseline "$FILM_COLOUR_BASELINE"); fi
    "$py" engine/tests/film_colour.py "${args[@]}"
    xcrun clang++ -std=c++20 -Iengine/src/gpu -Iengine/third_party/metal-cpp \
        engine/tests/metal_encoder_cleanup.cpp engine/src/gpu/{metal_gpu,metal_impl}.cpp \
        -framework Metal -framework Foundation -o "$out/metal-encoder-cleanup"
    for scenario in frame close; do
        MTL_DEBUG_LAYER=1 "$out/metal-encoder-cleanup" engine/build/spektrafilm.metallib "$scenario"
    done
} >"$out/metal.log" 2>&1
echo "macOS bundle, settings/cache contracts and synthetic TIFF export"
{
    engine/build.sh bundle
    modern_UI/Spektrafilm/Tools/check-bundle-resources.sh
    python3 modern_UI/Spektrafilm/Tools/check-desktop-catalog.py
    xcodebuild -project modern_UI/Spektrafilm/Spektrafilm.xcodeproj -scheme SpektrafilmTests \
        -configuration Debug -destination 'platform=macOS' -derivedDataPath "$out/macos" \
        CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO \
        -only-testing:SpektrafilmTests/LocalizationTests \
        -only-testing:SpektrafilmTests/ParamsTests \
        -only-testing:SpektrafilmTests/SessionDisplayCacheTests/testRAWSharpeningSeparatesDecodeAndPrintKeysButNotFlatFiles \
        -only-testing:SpektrafilmTests/MobileDesktopContractTests/testExportDesktopControlContract \
        -only-testing:SpektrafilmTests/PerformanceStressTests/testSyntheticLargeTIFFWithFilmColourOffAndEdgeOn test
} >"$out/macos.log" 2>&1
printf 'PASS %s (automated gates only; device UI not covered)\n' "$sha" >"$out/result.txt"
cat "$out/result.txt"
