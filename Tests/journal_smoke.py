#!/usr/bin/env python3
"""Run Journal regressions against a temporary library across three processes."""
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parents[1]


def main():
    arch = platform.machine()
    sdk = os.environ.get("FIELDNOTE_SDK") or subprocess.check_output(
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True
    ).strip()
    with tempfile.TemporaryDirectory(prefix="fieldnote-journal-") as directory:
        root = Path(directory)
        fixture = root / "Library"
        fixture.mkdir()
        (fixture / "Folders.json").write_text("[]")
        source = root / "Sources"
        shutil.copytree(repo / "Sources", source)
        app = source / "App.swift"
        # Test the real restore path without starting account sync or reminders.
        app.write_text(app.read_text().replace("@main\nfinal class FieldnoteApp", "final class FieldnoteApp", 1)
                       + "\nextension Workspace { func restoreFixture() { restoreSettings() } }\n")
        executable = root / "journal-smoke"
        subprocess.run([
            "xcrun", "swiftc", "-Onone", "-enable-batch-mode", "-j", "3", "-sdk", sdk, "-target", f"{arch}-apple-macos14.0",
            "-I", repo / "build/cmark", "-I", repo / "Vendor/cmark-gfm/src",
            "-I", repo / "Vendor/cmark-gfm/extensions", "-import-objc-header", repo / "Resources/CMark.h",
            *sorted(source.glob("*.swift")), repo / "Tests/JournalHarness.swift",
            repo / f"build/{arch}/libcmark.a", "-o", executable
        ], check=True)
        for mode, zone in [("seed", "Asia/Kolkata"), ("edit", "America/New_York"), ("restore", "Pacific/Auckland")]:
            subprocess.run([executable, fixture, mode], check=True, timeout=30, env={**os.environ, "TZ": zone})
    print("Journal smoke tests passed")


if __name__ == "__main__":
    main()
