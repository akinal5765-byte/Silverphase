"""Run the shipping Debug PTP/IP parser against a socket-free byte fixture."""
from pathlib import Path
import subprocess
import tempfile

test_dir = Path(__file__).resolve().parent
origin = (test_dir / "../../Sources/MobileTetherWiFiSession.swift").read_text()
adapter_start = origin.index("nonisolated private final class MobileTetherWiFiWire")
adapter_end = origin.index("private extension Data", adapter_start)
fixtures = test_dir / "WiFiPTPFixtures"
mock = (fixtures / "MockWire.swift.txt").read_text()

with tempfile.TemporaryDirectory(prefix="silverphase-wifi-fixtures-") as work:
    work = Path(work)
    (work / "FixtureSession.swift").write_text(origin[:adapter_start] + mock + origin[adapter_end:])
    subprocess.run(
        ["xcrun", "swiftc", "-module-cache-path", str(work / "cache"),
         "-swift-version", "6", "-D", "SILVERPHASE_APP", "-D", "DEBUG",
         "FixtureSession.swift", str((test_dir / "../../Sources/MobileImportedPhotoMarks.swift").resolve()), str((test_dir / "../../Sources/MobileSonyCardCatalog.swift").resolve()), str(fixtures / "Fixtures.swift"), "-o", "fixtures"],
        cwd=work, check=True,
    )
    subprocess.run(["./fixtures"], cwd=work, check=True)
