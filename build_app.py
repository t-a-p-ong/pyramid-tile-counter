"""Build "Pyramid Tile Counter.app" into build/ with Apple's Swift compiler (needs Xcode
or the Command Line Tools). Run it with the Python that has numpy and Pillow:

    python3 build_app.py
"""
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

VERSION = "2.1"

source = Path(__file__).resolve().parent
app = source / "build" / "Pyramid Tile Counter.app"
if app.exists():
    shutil.rmtree(app)
contents = app / "Contents"
resources = contents / "Resources"
macos = contents / "MacOS"
resources.mkdir(parents=True)
macos.mkdir()
shutil.copy2(source / "uzone_map.py", resources / "uzone_map.py")
shutil.copy2(source / "AppIcon.icns", resources / "AppIcon.icns")
# The app tries this Python first, then the usual install places.
(resources / "runtime.json").write_text(json.dumps({"python": sys.executable}, indent=2) + "\n")
with (contents / "Info.plist").open("wb") as handle:
    plistlib.dump({
        "CFBundleExecutable": "UzoneMap",
        "CFBundleIconFile": "AppIcon",
        "CFBundleIdentifier": "local.uzone.map",
        "CFBundleName": "Pyramid Tile Counter",
        "CFBundleDisplayName": "Pyramid Tile Counter",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": VERSION,
        "CFBundleVersion": VERSION,
        "LSMinimumSystemVersion": "13.0",
        "NSHighResolutionCapable": True,
        "CFBundleDocumentTypes": [{
            "CFBundleTypeName": "Map Image",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": ["public.image"],
        }],
    }, handle)
cache = Path(tempfile.gettempdir()) / "pyramid-tile-counter-swift-cache"
environment = os.environ.copy()
environment["MACOSX_DEPLOYMENT_TARGET"] = "13.0"
# One binary for both Apple silicon and Intel Macs.
slices = []
with tempfile.TemporaryDirectory() as work:
    for arch in ("arm64", "x86_64"):
        out = Path(work) / arch
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O",
                        "-target", f"{arch}-apple-macos13.0",
                        "-module-cache-path", str(cache), "-framework", "AppKit",
                        str(source / "UzoneMap.swift"), "-o", str(out)],
                       check=True, env=environment)
        slices.append(str(out))
    subprocess.run(["lipo", "-create", *slices, "-output", str(macos / "UzoneMap")], check=True)
subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
print(app)
