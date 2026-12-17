#!/bin/bash
# Standalone comparison build only. Does not install or launch the app.
set -euo pipefail
cd "$(dirname "$0")/.."
export SILVERPHASE_LOCAL_MATERIALS=0
unset SILVERPHASE_FILM_DAMAGE_ATLAS_DIR

# Use an ordinary public checkout staged once with engine/build.sh bundle.
# The study metallib must never be staged into source-tree app resources.
normal=modern_UI/Spektrafilm/Spektrafilm/Resources/engine/spektrafilm.metallib
if ! cmp -s engine/resources/spektrafilm.metallib "$normal"; then
    echo 'First run SILVERPHASE_LOCAL_MATERIALS=0 engine/build.sh bundle' >&2
    exit 1
fi
engine/build.sh virtual-scan
study=engine/build/virtual-scan/resources/spektrafilm.metallib
derived="$PWD/build/VirtualScanStudy"
name='Silverphase Scan Study'
identifier='com.silverphase.editor.virtualscan.study'

xcodebuild -project modern_UI/Spektrafilm/Spektrafilm.xcodeproj \
    -scheme Spektrafilm -configuration Release -derivedDataPath "$derived" -jobs 3 \
    "PRODUCT_NAME=$name" PRODUCT_MODULE_NAME=Silverphase \
    "PRODUCT_BUNDLE_IDENTIFIER=$identifier" CODE_SIGNING_ALLOWED=NO \
    'OTHER_SWIFT_FLAGS=$(inherited) -DSILVERPHASE_DIGITAL_SCAN_LAB' \
    'OTHER_CPLUSPLUSFLAGS=$(inherited) -DSILVERPHASE_VIRTUAL_SCAN_STUDY=1' build

app="$derived/Build/Products/Release/$name.app"
info="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == "$identifier" ]]
[[ "$(plutil -extract CFBundleName raw "$info")" == "$name" ]]
grep -aq 'spk_virtual_scan' "$app/Contents/MacOS/$name"
cp "$study" "$app/Contents/Resources/Resources/engine/spektrafilm.metallib"
cmp engine/resources/spektrafilm.metallib "$normal"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Local study only: $app"
