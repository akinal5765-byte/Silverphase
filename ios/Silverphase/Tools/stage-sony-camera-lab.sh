#!/usr/bin/env bash
# Sign a local app copy; never provisions identifiers or installs.
set -euo pipefail
src=${1:?Usage: SIGN_IDENTITY=... stage-sony-camera-lab.sh UNSIGNED_APP PROFILE NEW_APP}
profile=${2:?Pass the dedicated Sony lab device profile}
dst=${3:?Pass a new output .app path}
: "${SIGN_IDENTITY:?Use an existing Apple Development signing identity}"
base="$(cd "$(dirname "$0")" && pwd)"
[[ "$src" == *.app && "$dst" == *.app && -d "$src" && ! -e "$dst" ]]
repo="$(cd "$base/../../.." && pwd)"
for pack in FilmDamageScreened FilmDamageUnified; do
    case "$pack" in
        FilmDamageScreened) source=screened-20261205-a ;;
        FilmDamageUnified) source=unified-20261205 ;;
    esac
    for file in atlas.json atlas.u8; do
        if ! cmp -s "$src/AppResources/$pack/$file" "$repo/assets/film-damage/$source/$file"; then
            echo "Missing or stale public film damage resource: $pack/$file" >&2
            exit 1
        fi
    done
done
if [[ -e "$src/AppResources/FilmDamageV06/atlas.json" || -e "$src/AppResources/FilmDamageV06/atlas.u8" ]]; then
    echo "Camera Lab must not contain a private film damage atlas." >&2
    exit 1
fi
tmp="$(mktemp -d "$(dirname "$dst")/.sony-camera-stage.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ent="$tmp/entitlements.plist"
app="$tmp/Silverphase.app"
python3 - "$profile" "$ent" "$base/SonyCameraLab.entitlements" <<'PY'
import plistlib, subprocess, sys
from pathlib import Path
profile, output, desired = sys.argv[1:]
p = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", profile]))
needs = plistlib.loads(Path(desired).read_bytes())
team, = p["TeamIdentifier"]
identifier = "com.silverphase.editor.sonycameralab"
e = p["Entitlements"]
if e.get("application-identifier") != team+"."+identifier or not p.get("ProvisionedDevices") or not e.get("get-task-allow"):
    sys.exit("A development profile for the separate com.silverphase.editor.sonycameralab ID is required.")
for k,v in needs.items():
    if e.get(k) != v:
        sys.exit("Test profile is missing "+k)
needs.update({"application-identifier":team+"."+identifier, "com.apple.developer.team-identifier":team, "get-task-allow":True})
Path(output).write_bytes(plistlib.dumps(needs))
PY
ditto "$src" "$app"
# The lab is standalone: no release camera extensions or shared gallery.
rm -rf "$app/PlugIns" "$app/Extensions"
cp "$profile" "$app/embedded.mobileprovision"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.silverphase.editor.sonycameralab' "$app/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Silverphase Camera Lab' "$app/Info.plist"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :SilverphaseCameraLabMode' "$app/Info.plist")" != SILVERPHASE_SONY_CAMERA_LAB ]]; then
    echo 'This build does not include the Sony camera browser.' >&2; exit 1
fi
# Camera Lab alone may request continued execution of a user-selected Wi-Fi
# import. Use the staged app's identity; never alter the shipping Info.plist.
python3 - "$app/Info.plist" <<'PLIST'
import plistlib, sys
from pathlib import Path
p = Path(sys.argv[1])
info = plistlib.loads(p.read_bytes())
info["BGTaskSchedulerPermittedIdentifiers"] = [info["CFBundleIdentifier"] + ".cameraImport.*"]
info["UIBackgroundModes"] = list(dict.fromkeys([*info.get("UIBackgroundModes", []), "processing"]))
p.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
PLIST
while IFS= read -r -d '' item; do
    codesign --force --sign "$SIGN_IDENTITY" "$item"
done < <(find "$app" -name '*.dylib' -type f -print0)
codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ent" "$app"
codesign --verify --deep --strict "$app"
mv -n "$app" "$dst"
test ! -e "$app"
