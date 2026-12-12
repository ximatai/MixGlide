#!/bin/zsh
# Build a local Release archive with no provisioning, uploads, or review commands.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
out="$(mktemp -d "$PWD/build/release.XXXXXX")"
archive="$out/MixGlide.xcarchive"
printf 'Local archive: %s\n' "$archive"
trap 'rm -rf "$out/DerivedData"' EXIT
xcodebuild -quiet -project MixGlide.xcodeproj -scheme MixGlide \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$out/DerivedData" -archivePath "$archive" -jobs 3 \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  COMPILER_INDEX_STORE_ENABLE=NO archive
python3 scripts/audit-bundle.py "$archive/Products/Applications/MixGlide.app"
