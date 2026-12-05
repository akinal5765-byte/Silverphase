#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
project="$(cd "$here/../.." && pwd)"
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: $0 LOCAL_MASK_LIBRARY_V06.zip [NEW_OUTPUT_DIRECTORY]" >&2
    exit 2
fi
archive="$1"
out="${2:-$(mktemp -d "${TMPDIR:-/tmp}/silverphase-damage-lab.XXXXXX")}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
bundle="$out/Silverphase Film Damage Lab.app"
if [[ -e "$bundle" ]]; then
    echo "Lab output already exists; choose a new output directory." >&2
    exit 2
fi
"${PYTHON:-python3}" "$here/pack-atlas.py" "$archive" "$out/atlas"
export SILVERPHASE_LOCAL_MATERIALS=0
repo="$(cd "$project/../.." && pwd)"
"$repo/engine/build.sh" bundle
xcodebuild -project "$project/Spektrafilm.xcodeproj" -scheme Spektrafilm -configuration Release \
    -destination platform=macOS -derivedDataPath "$out/DerivedData" \
    PRODUCT_BUNDLE_IDENTIFIER=com.silverphase.editor.film-damage-atlasqa \
    'MTL_PREPROCESSOR_DEFINITIONS=$(inherited) SILVERPHASE_FILM_DAMAGE_LAB=1' \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILVERPHASE_FILM_DAMAGE_LAB' build
src="$out/DerivedData/Build/Products/Release/Silverphase.app"
stage="$(mktemp -d "$out/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
target="$stage/Silverphase Film Damage Lab.app"
ditto "$src" "$target"
resources="$target/Contents/Resources/FilmDamageV06"
mkdir -p "$resources"
cp "$out/atlas/atlas.json" "$out/atlas/atlas.u8" "$resources/"
screened="$target/Contents/Resources/FilmDamageScreened"
mkdir -p "$screened"
cp "$repo/assets/film-damage/screened-20261205-a/"{atlas.json,atlas.u8} "$screened/"
unified="$target/Contents/Resources/FilmDamageUnified"
mkdir -p "$unified"
cp "$repo/assets/film-damage/unified-20261205/"{atlas.json,atlas.u8} "$unified/"
/usr/bin/codesign --force --sign - --preserve-metadata=identifier,entitlements "$target"
/usr/bin/codesign --verify --deep --strict "$target"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$target/Contents/Info.plist")" = com.silverphase.editor.film-damage-atlasqa
mv "$target" "$bundle"
printf '%s\n' "$bundle"
