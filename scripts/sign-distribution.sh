#!/bin/zsh
# Called on a staged copy only. Re-sign Sparkle from the inside out because
# the local archive is exported manually, not via Xcode's Organizer.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -d "$1/Contents" && -n "$2" ]] || exit 2
app="$1"
identity="$2"
framework="$app/Contents/Frameworks/Sparkle.framework"
version="$framework/Versions/B"
flags=(--force --sign "$identity" --options runtime)
if [[ "$identity" != - ]]; then flags+=(--timestamp); fi
for helper in XPCServices/Installer.xpc XPCServices/Downloader.xpc Autoupdate Updater.app; do
  codesign "${flags[@]}" "$version/$helper"
done
codesign "${flags[@]}" "$framework"

# Raw codesign does not expand Xcode build variables in entitlements.
info="$app/Contents/Info.plist"
bundle="$(plutil -extract CFBundleIdentifier raw "$info")"
[[ "$bundle" == com.aruistar.mixglide ]]
/usr/libexec/PlistBuddy -c "Merge scripts/updates.plist" "$info"
rights="$(mktemp "${TMPDIR:-/tmp}/mixglide-sign.XXXXXX")"
trap 'rm -f "$rights"' EXIT
cp MixGlide.entitlements "$rights"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.temporary-exception.mach-lookup.global-name array' \
  -c "Add :com.apple.security.temporary-exception.mach-lookup.global-name:0 string $bundle-spks" \
  -c "Add :com.apple.security.temporary-exception.mach-lookup.global-name:1 string $bundle-spki" "$rights"
codesign "${flags[@]}" --entitlements "$rights" "$app"
codesign --verify --deep --strict "$app"
