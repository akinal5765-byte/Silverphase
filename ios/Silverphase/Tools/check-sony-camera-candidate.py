#!/usr/bin/env python3
"""Verify the non-Debug unsigned camera archive and option isolation."""
import argparse
import json
from pathlib import Path
import plistlib
import sys

FLAG = "SILVERPHASE_SONY_CAMERA_CANDIDATE"
APP = "com.silverphase.editor"
EXTENSIONS = {APP + ".camera-control", APP + ".locked-camera"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_settings(rows, candidate):
    by_id = {row["buildSettings"].get("PRODUCT_BUNDLE_IDENTIFIER"): row["buildSettings"] for row in rows}
    require({APP, *EXTENSIONS} <= by_id.keys(), "App and both extension targets must be present")
    for bundle_id in (APP, *EXTENSIONS):
        settings = by_id[bundle_id]
        flags = set(settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split())
        require("DEBUG" not in flags, f"Debug compilation in Release target {bundle_id}")
        require(settings.get("CONFIGURATION") == "Release", f"{bundle_id}: expected Release")
        require((FLAG in flags) == (candidate and bundle_id == APP), f"{bundle_id}: unexpected camera flag")
        require(settings.get("CODE_SIGNING_ALLOWED") == "NO", f"{bundle_id}: signing must be disabled")
        if bundle_id == APP:
            name = Path(settings["INFOPLIST_FILE"]).name
            expect = "CameraCandidate-Info.plist" if candidate else "Info.plist"
            require(name == expect, f"{bundle_id}: expected {expect}, found {name}")
        else:
            require(Path(settings["INFOPLIST_FILE"]).name != "CameraCandidate-Info.plist",
                    f"{bundle_id}: must keep its own plist")


def check_archive(archive):
    app = archive / "Products" / "Applications" / "Silverphase.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == APP, "Unexpected app identifier")
    require(info.get("SilverphaseCameraReleaseCandidate") is True, "No candidate marker")
    require(info.get("BGTaskSchedulerPermittedIdentifiers") == [APP + ".cameraImport.*"],
            "Background grant identifier must match the final bundle ID")
    require(info.get("UIBackgroundModes") == ["processing"], "Only background processing is expected")
    require(info.get("NSAccessorySetupKitSupports") == ["Bluetooth"] and
            info.get("NSBluetoothAlwaysUsageDescription") and info.get("NSLocalNetworkUsageDescription"),
            "Missing selected camera authorization keys")
    require("NSBonjourServices" not in info, "Camera candidate must not expose FTP Bonjour")
    executable = (app / info["CFBundleExecutable"]).read_bytes()
    require(b"MobileSonyCameraLink" in executable, "Camera code is missing from the optimized app")
    require(b"SonyCameraConnection.log" not in executable and b"--camera-shared-gallery-fixture" not in executable,
            "Camera debug logging or a simulator fixture leaked into the archive")
    require(not list(app.rglob("embedded.mobileprovision")), "Candidate must be unsigned")
    for directory in app.rglob("*.appex"):
        extension = plistlib.loads((directory / "Info.plist").read_bytes())
        require(extension["CFBundleIdentifier"] in EXTENSIONS, "An unexpected extension was included")
        require(extension["CFBundleShortVersionString"] == info["CFBundleShortVersionString"] and
                extension["CFBundleVersion"] == info["CFBundleVersion"], "App/extension versions do not match")
        require("SilverphaseCameraReleaseCandidate" not in extension, "Candidate metadata leaked into an extension")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--ordinary-settings", action="store_true")
    mode.add_argument("--candidate-settings", action="store_true")
    mode.add_argument("--archive", type=Path)
    args = parser.parse_args()
    if args.archive is not None:
        check_archive(args.archive)
    else:
        check_settings(json.load(sys.stdin), candidate=args.candidate_settings)
    print("Sony camera candidate check passed.")


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, ValueError, plistlib.InvalidFileException) as exc:
        sys.exit(f"Sony camera candidate check failed: {exc}")
