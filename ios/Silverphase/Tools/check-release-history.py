#!/usr/bin/env python3
"""Check that version bumps come with a new, newest-first in-app history entry."""
import plistlib
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
info = plistlib.loads((root / "Info.plist").read_bytes())
source = (root / "Sources/SilverphaseApp.swift").read_text()
current = info["CFBundleShortVersionString"]
version_re = r"[0-9]+(?:\.[0-9]+){2}"
versions = re.findall(r'ReleaseEntry\(version: "(' + version_re + r')", notes: \[\s*T\(', source)
order = lambda version: tuple(map(int, version.split(".")))
if not versions or versions[0] != current:
    raise SystemExit(f"Add Version History notes for {current} above the earlier releases.")
if len(versions) != len(set(versions)) or versions != sorted(versions, key=order, reverse=True):
    raise SystemExit("Release entries must be unique and newest first.")
print("Latest in-app release notes match " + current)
