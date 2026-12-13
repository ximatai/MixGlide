#!/usr/bin/env python3
"""Check a signed macOS product without launching it or accessing any user data."""
import argparse
from pathlib import Path
import plistlib
import subprocess


def require(condition, message):
    if not condition:
        raise SystemExit("FAIL: " + message)


parser = argparse.ArgumentParser()
parser.add_argument("bundle", type=Path)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--beta", action="store_true", help="expect local review commands")
mode.add_argument("--debug", action="store_true", help="allow Xcode's debug entitlement and debug dylib")
mode.add_argument("--development-team", metavar="TEAM_ID", help="verify Apple Development signing for a Release build")
mode.add_argument("--developer-id", metavar="TEAM_ID", help="require a timestamped Developer ID Application signature")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
app = args.bundle
contents = app / "Contents"
resources = contents / "Resources"
binary = contents / "MacOS" / "MixGlide"
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
team = args.developer_id if args.developer_id is not None else args.development_team
if team is not None:
    require(bool(team), "Missing team identifier")
    identity = "Developer ID Application" if args.developer_id else "Apple Development"
    signature = subprocess.check_output(
        ["codesign", "-dvvv", str(app)], stderr=subprocess.STDOUT, text=True).splitlines()
    require(any(line.startswith(f"Authority={identity}:") for line in signature),
            f"Expected a {identity} signature")
    require(f"TeamIdentifier={team}" in signature, "Unexpected signing team")
    require(any(line.startswith("CodeDirectory ") and "runtime" in line for line in signature),
            "Hardened Runtime is disabled")
    if args.developer_id:
        require(any(line.startswith("Timestamp=") for line in signature), "No secure timestamp")
    print(f"PASS: {identity} signature, expected team and Hardened Runtime")
source = plistlib.loads((root / "Info.plist").read_bytes())
info = plistlib.loads((contents / "Info.plist").read_bytes())
for key, value in source.items():
    require(info.get(key) == value, f"Built {key} differs from Info.plist")
require(app.name == "MixGlide.app" and info["CFBundleIdentifier"] == "com.aruistar.mixglide"
        and all(info[key] == "MixGlide" for key in ("CFBundleName", "CFBundleDisplayName", "CFBundleExecutable")),
        "Unexpected product identity")
require(info.get("CFBundleIconName") == "AppIcon" and info.get("CFBundleIconFile") == "AppIcon",
        "Missing macOS icon metadata")
for resource in ("Assets.car", "AppIcon.icns", "PrivacyInfo.xcprivacy"):
    require((resources / resource).stat().st_size > 0, f"Missing resource: {resource}")
for language in ("en", "zh-Hans"):
    for table in ("InfoPlist", "Localizable"):
        # Xcode may write UTF-16, binary plists or OpenStep .strings.
        path = resources / f"{language}.lproj" / f"{table}.strings"
        strings = plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", str(path)]))
        require(bool(strings), f"Empty {language}/{table}")
        require(not any("AppMixer" in s for s in strings.values()), f"Old product name in {language}/{table}")
manifest = plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes())
require(manifest == plistlib.loads((root / "Resources/PrivacyInfo.xcprivacy").read_bytes()),
        "Built privacy manifest differs from source")
require(not manifest["NSPrivacyTracking"] and not manifest["NSPrivacyCollectedDataTypes"]
        and any(t["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults"
                and "CA92.1" in t["NSPrivacyAccessedAPITypeReasons"] for t in manifest["NSPrivacyAccessedAPITypes"]),
        "Unexpected privacy declarations")
entitlements = plistlib.loads(subprocess.check_output(
    ["codesign", "-d", "--entitlements", "-", "--xml", str(app)], stderr=subprocess.DEVNULL))
required = {"com.apple.security.app-sandbox", "com.apple.security.device.audio-input"}
require(all(entitlements.get(key) is True for key in required), "Missing sandbox or audio capability")
allowed = required | {"com.apple.application-identifier", "com.apple.developer.team-identifier",
                      "com.apple.security.get-task-allow", "keychain-access-groups"}
require(set(entitlements) <= allowed and (args.debug or not entitlements.get("com.apple.security.get-task-allow")),
        "Unexpected entitlement or debugging enabled")
executable = binary.read_bytes()
# In an Xcode Debug build the main executable may be only a launch stub.
debug_library = binary.with_name("MixGlide.debug.dylib")
if debug_library.exists():
    require(args.debug, "Debug library in a non-Debug build")
    executable += debug_library.read_bytes()
# WebKit attribution is optional at runtime. Strong linking would make the
# entire app unable to start on a system without the undocumented symbol.
lookup = b"responsibility_get_pid_responsible_for_pid"
require(lookup in executable, "Missing optional WebKit lookup")
for image in (binary, debug_library):
    if image.exists():
        require(lookup not in subprocess.check_output(["nm", "-u", str(image)]),
                "WebKit lookup must not be a link dependency")
for symbol in (b"_proc_pidinfo", b"_proc_pidpath",
               b"x-apple.systempreferences:"):
    require(symbol not in executable, "Legacy process lookup or settings URL present")
# Swift can inline strings of up to 15 bytes directly into instructions.
# Exercise the short switches in the beta tests instead of scanning for them.
for flag in (b"--review-settings", b"--review-general", b"--acceptance-check", b"--beta-import-preferences",
             b"--beta-verify-preferences", b"--beta-collect-review", b"--beta-processing", b"--localization-check"):
    require((flag in executable) == args.beta, "Unexpected local review command set: " + flag.decode())
if not args.beta:
    require(b"ScreenCaptureKit.framework" not in executable, "Local screenshot dependency in release build")
print("PASS: MixGlide identity, icon, localizations, privacy manifest, sandbox, optional WebKit lookup and build mode")
