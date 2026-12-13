#!/bin/zsh
# Build a local Release archive. Never request provisioning updates or upload it.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# == 0 )) || [[ $# == 1 && "$1" == --test-dmg ]]; then
  kind=release
  signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
  audit=()
elif (( $# == 2 )) && [[ "$1" == --development && "$2" =~ '^[A-Z0-9]{10}$' ]]; then
  kind=development
  signing=(CODE_SIGN_STYLE=Automatic "CODE_SIGN_IDENTITY=Apple Development" "DEVELOPMENT_TEAM=$2")
  audit=(--development-team "$2")
else
  printf 'Usage: %s [--test-dmg | --development TEAM_ID]\n' "$0" >&2
  exit 2
fi
mkdir -p build
out="$(mktemp -d "$PWD/build/$kind.XXXXXX")"
archive="$out/MixGlide.xcarchive"
printf 'Local archive: %s\n' "$archive"
trap 'rm -rf "$out/DerivedData"' EXIT
xcodebuild -quiet -onlyUsePackageVersionsFromResolvedFile -project MixGlide.xcodeproj -scheme MixGlide \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$out/DerivedData" -archivePath "$archive" -jobs 3 \
  "${signing[@]}" COMPILER_INDEX_STORE_ENABLE=NO archive
# Keep only the pinned Sparkle release tools after DerivedData is removed.
tools="$out/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"
mkdir "$out/sparkle-bin"
cp "$tools"/{generate_appcast,generate_keys} "$out/sparkle-bin/"
python3 scripts/audit-bundle.py "${audit[@]}" "$archive/Products/Applications/MixGlide.app"
./scripts/check-localization.sh --resources-only "$archive/Products/Applications/MixGlide.app"
if [[ "${1:-}" == --test-dmg ]]; then
  ./scripts/package-release.sh --test-dmg "$archive"
  ./Tests/run-update-checks.sh "$archive/Products/Applications/MixGlide.app" "$out/sparkle-bin"
fi
