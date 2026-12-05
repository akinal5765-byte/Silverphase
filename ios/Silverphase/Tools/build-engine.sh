#!/bin/bash
# iOS host of the current engine. Derived from the working poc/ios probe;
# resources and sources come from this checkout, never the old PoC worktree.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
repo=$(CDPATH= cd -- "$here/../.." && pwd)
sdk=${PLATFORM_NAME:-${1:-iphonesimulator}}
case "$sdk" in
    iphoneos) target=arm64-apple-ios18.0; metal_min=-mios-version-min=18.0 ;;
    iphonesimulator) target=arm64-apple-ios18.0-simulator; metal_min=-mios-simulator-version-min=18.0 ;;
    *) echo "Unsupported iOS platform: $sdk" >&2; exit 1 ;;
esac
sony_lab=false
if [[ "${CONFIGURATION:-}" == Debug && "${SILVERPHASE_CAMERA_LAB_FLAGS:-}" == SILVERPHASE_SONY_CAMERA_LAB ]]; then
    sony_lab=true
    if [[ " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " != *" SILVERPHASE_FILM_DAMAGE_LAB "* ]]; then
        echo "Camera Lab must include public film damage. Set SILVERPHASE_CAMERA_LAB_DAMAGE_FLAGS=SILVERPHASE_FILM_DAMAGE_LAB." >&2
        exit 1
    fi
fi
out=${DERIVED_FILE_DIR:-$here/build/$sdk}
mkdir -p "$out/objects" "$out/air" "$out/module-cache"
export CLANG_MODULE_CACHE_PATH="$out/module-cache"
includes=(-I"$repo/engine/include" -I"$repo/engine/src" -I"$repo/engine/src/core" -I"$repo/engine/third_party/metal-cpp")
# Headers are dependencies too. Hashes prevent a stale library from silently
# surviving a source edit, including additions to the current engine.
fingerprint=$(find "$repo/engine/src" "$repo/engine/include" "$repo/engine/third_party/metal-cpp" -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256)
toolchain=$(xcrun --sdk "$sdk" --show-sdk-path)
compiler=$(xcrun --sdk "$sdk" clang++ --version)
script_hash=$(shasum -a 256 "$here/Tools/build-engine.sh")
stamp="$fingerprint $toolchain $target $compiler $script_hash"
if [[ ! -f "$out/stamp" || "$(cat "$out/stamp")" != "$stamp" ]]; then
    for src in "$repo"/engine/src/{core,gpu,pipeline}/*.cpp; do
        xcrun --sdk "$sdk" clang++ -std=c++20 -O2 -target "$target" "${includes[@]}" -c "$src" -o "$out/objects/$(basename "$src" .cpp).o"
    done
    objects=()
    for src in "$repo"/engine/src/{core,gpu,pipeline}/*.cpp; do objects+=("$out/objects/$(basename "$src" .cpp).o"); done
    rm -f "$out/libSilverphaseEngine.a.tmp"
    xcrun --sdk "$sdk" ar rcs "$out/libSilverphaseEngine.a.tmp" "${objects[@]}"
    mv "$out/libSilverphaseEngine.a.tmp" "$out/libSilverphaseEngine.a"
    airs=()
    for src in "$repo"/engine/src/shaders/*.metal; do
        air="$out/air/$(basename "$src" .metal).air"
        xcrun --sdk "$sdk" metal -fmodules-cache-path="$out/module-cache" \
            -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise "$metal_min" -Werror -c "$src" -o "$air"
        airs+=("$air")
    done
    xcrun --sdk "$sdk" metallib "${airs[@]}" -o "$out/spektrafilm.metallib"
    echo "$stamp" > "$out/stamp"
fi
if [[ -n ${TARGET_BUILD_DIR:-} ]]; then
    resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/AppResources"
else
    resources="$out/AppResources"
fi
mkdir -p "$resources/engine" "$resources/Licenses"
rsync -a --delete --exclude='spektrafilm.metallib' "$repo/engine/resources/" "$resources/engine/"
cp "$out/spektrafilm.metallib" "$resources/engine/spektrafilm.metallib"
cp "$repo"/engine/resources_product/profiles/*.json "$resources/engine/profiles/"
cp "$repo"/engine/resources_product/paper_grades.json "$resources/engine/paper_grades.json"
xcrun --sdk macosx swift -sdk "$(xcrun --sdk macosx --show-sdk-path)" "$here/Tools/merge-neutral-filters.swift" \
    "$repo/engine/resources/neutral_print_filters.json" "$repo/engine/resources_product/neutral_print_filters.json" "$resources/engine/neutral_print_filters.json"
cp "$repo"/engine/resources_product/NOTICE.md "$resources/engine/PRODUCT_PROFILES_NOTICE.md"
cp "$repo"/engine/resources_product/UPSTREAM.json "$resources/engine/PRODUCT_PROFILES_UPSTREAM.json"
cp "$repo"/engine/resources_product/CINESTILL_NOTICE.md "$resources/engine/CINESTILL_NOTICE.md"
cp "$repo"/modern_UI/Spektrafilm/Spektrafilm/Resources/Licenses/* "$resources/Licenses/"
cp "$repo"/modern_UI/Spektrafilm/Spektrafilm/Resources/StockCatalog.json "$resources/StockCatalog.json"
rsync -a --delete "$repo/modern_UI/Spektrafilm/Spektrafilm/Resources/FilmCovers/" "$resources/FilmCovers/"

python3 "$repo/tools/stage-local-materials.py" "$resources"

cp "$here/Resources/DesktopControlDefaults.json" "$resources/DesktopControlDefaults.json"
# The desktop output transform is compiled unchanged for iOS as a UI library.
damage_flags=()
damage_identity=com.silverphase.editor.filmdamagelab
damage_target="$resources/FilmDamageV06"
screened_damage_target="$resources/FilmDamageScreened"
screened_damage_atlas="$repo/assets/film-damage/screened-20261205-a"
unified_damage_target="$resources/FilmDamageUnified"
unified_damage_atlas="$repo/assets/film-damage/unified-20261205"
stage_public_damage() {
    mkdir -p "$screened_damage_target" "$unified_damage_target"
    cp "$screened_damage_atlas/atlas.json" "$screened_damage_atlas/atlas.u8" "$screened_damage_target/"
    cp "$unified_damage_atlas/atlas.json" "$unified_damage_atlas/atlas.u8" "$unified_damage_target/"
}
if [[ "$sony_lab" == true ]]; then
    stage_public_damage
    # Import testing uses the public 1.4.6 library, never a local override.
    rm -f "$damage_target/atlas.json" "$damage_target/atlas.u8"
    damage_flags=(-DSILVERPHASE_FILM_DAMAGE_LAB=1 -DSILVERPHASE_IOS_FILM_DAMAGE_LAB=1)
elif [[ "${CONFIGURATION:-}" == Debug && "${PRODUCT_BUNDLE_IDENTIFIER:-}" == "$damage_identity" && " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " == *" SILVERPHASE_FILM_DAMAGE_LAB "* ]]; then
    atlas="${SILVERPHASE_FILM_DAMAGE_ATLAS_DIR:?Supply the local packed atlas directory for the film damage lab.}"
    if [[ ! -s "$atlas/atlas.json" || ! -s "$atlas/atlas.u8" ]]; then
        echo "Film damage lab requires a packed local atlas.json and atlas.u8." >&2; exit 1
    fi
    mkdir -p "$damage_target"
    cp "$atlas/atlas.json" "$atlas/atlas.u8" "$damage_target/"
    stage_public_damage
    damage_flags=(-DSILVERPHASE_FILM_DAMAGE_LAB=1 -DSILVERPHASE_IOS_FILM_DAMAGE_LAB=1)
elif [[ "${CONFIGURATION:-}" == Release && "${PRODUCT_BUNDLE_IDENTIFIER:-}" == com.silverphase.editor ]]; then
    stage_public_damage
    if [[ -n "${SILVERPHASE_FILM_DAMAGE_ATLAS_DIR:-}" ]]; then
        mkdir -p "$damage_target"
        cp "$SILVERPHASE_FILM_DAMAGE_ATLAS_DIR/atlas.json" "$SILVERPHASE_FILM_DAMAGE_ATLAS_DIR/atlas.u8" "$damage_target/"
    else
        rm -f "$damage_target/atlas.json" "$damage_target/atlas.u8"
    fi
    damage_flags=(-DSILVERPHASE_FILM_DAMAGE_LAB=1 -DSILVERPHASE_IOS_FILM_DAMAGE_LAB=1)
else
    # No private atlas or experimental shader code in normal builds, even
    # when reusing an existing build directory.
    for lab_target in "$damage_target" "$screened_damage_target" "$unified_damage_target"; do
        rm -f "$lab_target/atlas.json" "$lab_target/atlas.u8"
        if [[ -d "$lab_target" ]]; then rmdir "$lab_target" || { echo "Unexpected lab assets in the build." >&2; exit 1; }; fi
    done
fi
ui_stamp="$(shasum -a 256 "$repo/modern_UI/Spektrafilm/Spektrafilm/Canvas/Shaders.metal" "$here/Shaders/MobileView.metal") $sdk ${damage_flags[*]:-none}"
if [[ ! -f "$out/ui-stamp" || "$(cat "$out/ui-stamp")" != "$ui_stamp" ]]; then
    xcrun --sdk "$sdk" metal -fmodules-cache-path="$out/module-cache" -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise "$metal_min" ${damage_flags[@]+"${damage_flags[@]}"} -c "$repo/modern_UI/Spektrafilm/Spektrafilm/Canvas/Shaders.metal" -o "$out/ui.air"
    xcrun --sdk "$sdk" metal -fmodules-cache-path="$out/module-cache" -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise "$metal_min" -c "$here/Shaders/MobileView.metal" -o "$out/mobile-view.air"
    xcrun --sdk "$sdk" metallib "$out/ui.air" "$out/mobile-view.air" -o "$out/SilverphaseUI.metallib"
    echo "$ui_stamp" > "$out/ui-stamp"
fi
cp "$out/SilverphaseUI.metallib" "$resources/SilverphaseUI.metallib"
rsync -a "$repo/modern_UI/Spektrafilm/Spektrafilm/Resources/DI/" "$resources/DI/"

# Maintainer release builds use the existing local onboarding sample.
# Source checkouts without the sample still build the introductory pages.
onboarding_sample="${SILVERPHASE_ONBOARDING_SAMPLE:-$repo/private-fixtures/onboarding/OnboardingExample.jpg}"
rm -f "$resources/OnboardingExample.jpg"
if [ -f "$onboarding_sample" ]; then
    cp "$onboarding_sample" "$resources/OnboardingExample.jpg"
fi
