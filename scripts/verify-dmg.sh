#!/bin/zsh
# Read-only verification. Never launch or install the app on the image.
set -euo pipefail
if [[ $# != 2 || ( "$2" != --test-dmg && ! "$2" =~ '^[A-Z0-9]{10}$' ) ]]; then
  print -u2 "Usage: $0 IMAGE.dmg TEAM_ID|--test-dmg"
  exit 2
fi
dmg="${1:a}"
team="$2"
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
name="MixGlide-$version-arm64"
audit=()
if [[ "$team" == --test-dmg ]]; then
  name+="-LOCAL-ONLY"
else
  audit=(--developer-id "$team")
fi
[[ "${dmg:t}" == "$name.dmg" && -f "$dmg" && ! -L "$dmg" ]] || { print -u2 "Expected $name.dmg"; exit 1; }
(cd "${dmg:h}"; [[ "$(shasum -a 256 "$name.dmg")" == "$(<SHA256SUMS)" ]]) || { print -u2 "SHA256SUMS does not match the disk image"; exit 1; }
if [[ "$team" != --test-dmg ]]; then
  codesign --verify --strict -R "=anchor apple generic and certificate leaf[subject.OU] = \"$team\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi
hdiutil verify -quiet "$dmg"
mountpoint="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-image.XXXXXX")"
hdiutil attach -readonly -nobrowse -noautoopen -quiet -mountpoint "$mountpoint" "$dmg" || { rmdir "$mountpoint"; exit 1; }
trap 'hdiutil detach -quiet "$mountpoint"' EXIT
app="$mountpoint/MixGlide.app"
[[ -d "$app" && ! -L "$app" && "$(readlink "$mountpoint/Applications")" == /Applications ]]
[[ -f "$mountpoint/LICENSE.txt" && ! -L "$mountpoint/LICENSE.txt" ]]
cmp LICENSE "$mountpoint/LICENSE.txt"
python3 scripts/audit-bundle.py "${audit[@]}" "$app"
if [[ "$team" != --test-dmg ]]; then
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose=2 "$app"
fi
print "PASS: checksum, disk image, /Applications link, license and app bundle"
