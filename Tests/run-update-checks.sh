#!/bin/zsh
# Test distribution signing on an isolated archive copy. Never start MixGlide,
# look up a real signing key, publish anything or change the user's defaults.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -d "$1" && -x "$2/generate_appcast" ]] || exit 2
app="${1:a}"
./scripts/check-sparkle-tool.sh "$2"
export GENERATOR="${2:a}/generate_appcast"
work="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-updates.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir "$work"/{scripts,bin,stage,package}
cp Info.plist MixGlide.entitlements "$work/"
cp scripts/{updates.plist,sign-distribution.sh,generate-appcast.sh,verify-appcast.swift} "$work/scripts/"
ditto "$app" "$work/stage/MixGlide.app"
cd "$work"
ln -s "$GENERATOR" bin/generate_appcast
# The disposable private key only travels over a pipe to the pinned tool.
cat > prepare.sh <<'PREPARE'
set -euo pipefail
plutil -replace SUPublicEDKey -string "$(<test.pub)" scripts/updates.plist
./scripts/sign-distribution.sh stage/MixGlide.app -
info=stage/MixGlide.app/Contents/Info.plist
for option in SUEnableInstallerLauncherService SUEnableDownloaderService SURequireSignedFeed SUVerifyUpdateBeforeExtraction; do
  [[ "$(plutil -extract "$option" raw "$info")" == true ]]
done
[[ "$(plutil -extract SUAllowsAutomaticUpdates raw "$info")" == false ]]
[[ "$(plutil -extract SUEnableSystemProfiling raw "$info")" == false ]]
[[ "$(plutil -extract SUSignedFeedFailureExpirationInterval raw "$info")" == 0 ]]
[[ "$(plutil -extract SUScheduledCheckInterval raw "$info")" == 86400 ]]
! plutil -extract SUEnableAutomaticChecks raw "$info" >/dev/null 2>&1 || exit 1
codesign -d --entitlements - --xml stage/MixGlide.app 2>/dev/null | python3 -c '
import plistlib, sys
rights = plistlib.loads(sys.stdin.buffer.read())
assert rights["com.apple.security.app-sandbox"]
assert "com.apple.security.network.client" not in rights
assert rights["com.apple.security.temporary-exception.mach-lookup.global-name"] == ["com.aruistar.mixglide-spks", "com.aruistar.mixglide-spki"]'
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
hdiutil create -quiet -fs HFS+ -format UDZO -srcfolder stage -volname MixGlide "package/MixGlide-$version-arm64.dmg"
echo 'Offline rehearsal · 本地验收' > notes.txt
SPARKLE_STDIN=1 UPDATE_NOTES="$PWD/notes.txt" ./scripts/generate-appcast.sh "$PWD/bin" "$PWD/package"
PREPARE
swift - <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.publicKey.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: "test.pub"))
let process = Process()
process.executableURL = URL(fileURLWithPath: "/bin/zsh")
process.arguments = ["prepare.sh"]
let input = Pipe()
process.standardInput = input
try process.run()
try input.fileHandleForWriting.write(contentsOf: key.rawRepresentation.base64EncodedData())
try input.fileHandleForWriting.close()
process.waitUntilExit()
guard process.terminationStatus == 0 else { exit(process.terminationStatus) }

// Exercise version ordering with valid signatures so a rejection cannot be
// mistaken for a failed signature check.
let xml = try String(contentsOfFile: "package/appcast.xml", encoding: .utf8)
let body = xml.components(separatedBy: "<!-- sparkle-signatures:").first!
let build = Bundle(path: FileManager.default.currentDirectoryPath + "/stage/MixGlide.app")!
    .object(forInfoDictionaryKey: "CFBundleVersion") as! String
let version = Bundle(path: FileManager.default.currentDirectoryPath + "/stage/MixGlide.app")!
    .object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
for (label, delta, priorVersion) in [("older", -1, "0.0.0"), ("same", 0, "0.0.0"), ("higher", 1, "0.0.0"),
                                     ("same-version", -1, version), ("higher-version", -1, "99.0.0")] {
    let prior = Int(build)! + delta
    let content = body.replacingOccurrences(of: "<sparkle:version>\(build)</sparkle:version>",
                                            with: "<sparkle:version>\(prior)</sparkle:version>")
        .replacingOccurrences(of: "<sparkle:shortVersionString>\(version)</sparkle:shortVersionString>",
                              with: "<sparkle:shortVersionString>\(priorVersion)</sparkle:shortVersionString>") + "\n"
    let bytes = Data(content.utf8)
    let signature = try key.signature(for: bytes).base64EncodedString()
    let signed = content + "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(bytes.count)\n-->\n"
    try signed.write(toFile: "prior-\(label).xml", atomically: true, encoding: .utf8)
}
SWIFT
swiftc scripts/verify-appcast.swift -o verify
cp package/appcast.xml original.xml
./verify package original.xml
./verify package prior-older.xml
reject() {
  if ./verify package "$@" >/dev/null 2>&1; then
    print -u2 'Unexpected success verifying invalid update'
    exit 1
  fi
}
reject prior-same.xml
reject prior-higher.xml
reject prior-same-version.xml
reject prior-higher-version.xml
echo 'modified' >> package/appcast.xml
reject
cp original.xml package/appcast.xml
echo 'modified' > invalid.xml
reject invalid.xml
cp Info.plist original.plist
plutil -replace CFBundleVersion -string 999999 Info.plist
reject
mv original.plist Info.plist
cp scripts/updates.plist original.plist
plutil -replace SUPublicEDKey -string AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= scripts/updates.plist
reject
mv original.plist scripts/updates.plist
image=(package/*.dmg)
printf 'bad' | dd of="$image[1]" bs=1 count=3 conv=notrunc 2>/dev/null
reject
print 'PASS: signed Sparkle DMG and feed, monotonic builds, retries and tampering checks'
