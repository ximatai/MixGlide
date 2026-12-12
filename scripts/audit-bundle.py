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
parser.add_argument("--beta", action="store_true", help="expect local review commands")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
app = args.bundle
contents = app / "Contents"
resources = contents / "Resources"
binary = contents / "MacOS" / "MixGlide"
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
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
require(set(entitlements) <= allowed and not entitlements.get("com.apple.security.get-task-allow"),
        "Unexpected entitlement or debugging enabled")
executable = binary.read_bytes()
for symbol in (b"responsibility_get_pid_responsible_for_pid", b"_proc_pidinfo", b"_proc_pidpath",
               b"x-apple.systempreferences:"):
    require(symbol not in executable, "Legacy process lookup or settings URL present")
# Swift can inline strings of up to 15 bytes directly into instructions.
# Exercise the short switches in the beta tests instead of scanning for them.
for flag in (b"--review-settings", b"--acceptance-check", b"--beta-import-preferences",
             b"--beta-verify-preferences", b"--beta-collect-review", b"--beta-processing", b"--localization-check"):
    require((flag in executable) == args.beta, "Unexpected local review command set: " + flag.decode())
if not args.beta:
    require(b"ScreenCaptureKit.framework" not in executable, "Local screenshot dependency in release build")
print("PASS: MixGlide identity, icon, localizations, privacy manifest, sandbox, known private symbols and build mode")
