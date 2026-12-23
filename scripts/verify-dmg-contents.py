"""Check the installer layout and SDK in a mounted DMG or a test directory."""

import os
import pathlib
import plistlib
import re
import sys

MIN_SDK_MAJOR = 26

root = pathlib.Path(sys.argv[1])
visible = {item.name for item in root.iterdir() if not item.name.startswith(".")}
apps = visible & {"Brev.app", "Brev Nightly.app", "BrevMail.app"}
if len(apps) != 1 or visible != apps | {"Applications"}:
    sys.exit(f"Unexpected DMG contents: {sorted(visible)}; expected one Brev app and Applications")
app = root / next(iter(apps))
if not app.is_dir() or app.is_symlink() or not (app / "Contents/Info.plist").is_file():
    sys.exit("Missing app bundle in DMG")
link = root / "Applications"
if not link.is_symlink() or os.readlink(link) != "/Applications":
    sys.exit("DMG must contain an Applications symlink pointing to /Applications")
print("    OK: app bundle and Applications shortcut; no export logs/plists")

# Apps linked against an SDK older than macOS 26 run in compatibility mode on
# macOS 26+ and lose the system design, e.g. toolbar item glass (ADR-0080).
with open(app / "Contents/Info.plist", "rb") as handle:
    sdk = plistlib.load(handle).get("DTSDKName", "")
match = re.fullmatch(r"macosx(\d+)(?:\.\d+)*", sdk)
if not match or int(match.group(1)) < MIN_SDK_MAJOR:
    sys.exit(f"App was built with the {sdk or 'unknown'} SDK; release builds need macosx{MIN_SDK_MAJOR} or newer")
print(f"    OK: built with the {sdk} SDK")

# Sparkle's licence must travel with every binary copy (THIRD_PARTY_LICENSES.md).
if (app / "Contents/Frameworks/Sparkle.framework").exists():
    if not any(app.rglob("Sparkle-LICENSE.txt")):
        sys.exit("App embeds Sparkle but does not include Sparkle-LICENSE.txt")
    print("    OK: Sparkle licence included")
