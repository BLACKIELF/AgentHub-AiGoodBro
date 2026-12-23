"""Run the production snapshot parser with synthetic data only."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
services = root / "Sources/CodexUsageWidget/Services"
with tempfile.TemporaryDirectory(prefix="magpie-snapshot-") as directory:
    binary = Path(directory) / "fixture"
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library",
        services / "MagpieAccountReader.swift", services / "MagpieQuotaSnapshotStore.swift",
        root / "tests/MagpieQuotaSnapshotFixture.swift", "-o", binary,
    ], check=True, timeout=120)
    subprocess.run([binary], check=True, timeout=15)
