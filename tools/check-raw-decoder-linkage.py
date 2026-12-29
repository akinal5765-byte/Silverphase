#!/usr/bin/env python3
"""Reject references to the RAW 9 SDK globals in shipped Mach-O images."""
import pathlib
import re
import subprocess
import sys


MACH_O_MAGIC = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
}
RAW9_IMPORT = re.compile(r"\(undefined\).*\b_CIRAWDecoderVersion9(?:DNG)?\b")


def macho_files(path):
    for file in ([path] if path.is_file() else path.rglob("*")):
        if file.is_symlink() or not file.is_file():
            continue
        with file.open("rb") as stream:
            if stream.read(4) in MACH_O_MAGIC:
                yield file


def main():
    if len(sys.argv) < 2:
        sys.exit("Usage: check-raw-decoder-linkage.py APP_BUNDLE_OR_BINARY [...]")
    failed = False
    seen = set()
    for arg in sys.argv[1:]:
        path = pathlib.Path(arg)
        if not path.exists():
            print(f"Missing: {path}", file=sys.stderr)
            failed = True
            continue
        for binary in macho_files(path):
            if binary.resolve() in seen:
                continue
            seen.add(binary.resolve())
            result = subprocess.run(["xcrun", "nm", "-m", str(binary)],
                                    capture_output=True, text=True, check=False)
            if result.returncode:
                print(f"Could not inspect {binary}: {result.stderr}", file=sys.stderr)
                failed = True
                continue
            matches = [line.strip() for line in result.stdout.splitlines() if RAW9_IMPORT.search(line)]
            if matches:
                print(f"FAIL {binary}: {'; '.join(matches)}", file=sys.stderr)
                failed = True
            else:
                print(f"OK {binary}")
    if not seen:
        sys.exit("No Mach-O executable or library found; cannot verify linkage.")
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
