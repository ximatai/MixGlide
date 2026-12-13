#!/bin/zsh
# Generate one signed feed item for the exact, final, stapled disk image.
# The staging directory must not include the intermediate application.zip.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -x "$1/generate_appcast" && -d "$2" ]] || exit 2
tools="$1"
out="$2"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
name="MixGlide-$version-arm64"
base=https://github.com/ximatai/MixGlide/releases
work="$(mktemp -d "$out/feed.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp "$out/$name.dmg" "$work/"
if [[ -n "${UPDATE_NOTES:-}" ]]; then
  cp "$UPDATE_NOTES" "$work/$name.txt"
fi
signing=(--account com.aruistar.mixglide)
if [[ "${SPARKLE_STDIN:-}" == 1 ]]; then
  signing=(--ed-key-file -)
fi
"$tools/generate_appcast" "${signing[@]}" \
  --maximum-deltas 0 --download-url-prefix "$base/download/v$version/" \
  --link "$base" --full-release-notes-url "$base/tag/v$version" --embed-release-notes "$work"
swift scripts/verify-appcast.swift "$work"
mv "$work/appcast.xml" "$out/"
