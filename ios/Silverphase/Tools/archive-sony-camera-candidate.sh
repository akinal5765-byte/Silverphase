#!/usr/bin/env bash
# Produce an UNSIGNED internal archive with the App Store identities.
# Never changes capabilities or profiles, signs, exports, uploads or installs.
set -euo pipefail
archive=${1:?Usage: archive-sony-camera-candidate.sh /absolute/new.xcarchive /absolute/derived-data}
derived=${2:?Pass an isolated absolute derived-data path}
[[ "$archive" = /*.xcarchive && "$derived" = /* && ! -e "$archive" ]] || {
    echo 'Supply a new absolute .xcarchive path and isolated absolute derived-data path.' >&2
    exit 1
}
here="$(cd "$(dirname "$0")" && pwd)"
project="$here/../Silverphase.xcodeproj"
export SILVERPHASE_LOCAL_MATERIALS=0
args=(-project "$project" -scheme Silverphase -configuration Release -destination 'generic/platform=iOS'
      -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO)
camera=(SILVERPHASE_APP_RELEASE_INFO=CameraCandidate-Info.plist
        SILVERPHASE_CAMERA_CANDIDATE_FLAGS=SILVERPHASE_SONY_CAMERA_CANDIDATE)
python3 "$here/gen-project.py" --check
python3 "$here/check-release-identity.py"
check_settings() {
    local mode=$1
    shift
    xcodebuild -project "$project" -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO \
        -target Silverphase -target CameraControl -target LockedCamera "$@" -showBuildSettings -json |
        python3 "$here/check-sony-camera-candidate.py" "--$mode-settings"
}
check_settings ordinary
check_settings candidate "${camera[@]}"
xcodebuild "${args[@]}" "${camera[@]}" -archivePath "$archive" archive
python3 "$here/check-release-identity.py" "$archive"
python3 "$here/check-sony-camera-candidate.py" --archive "$archive"
