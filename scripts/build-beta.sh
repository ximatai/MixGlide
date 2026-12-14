#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )) || [[ -n "${1:-}" && "${1:-}" != --live-readonly ]]; then
  printf 'Usage: %s [--live-readonly]\n' "$0" >&2
  exit 2
fi
version="$(plutil -extract CFBundleShortVersionString raw -o - Info.plist)"
number="$(plutil -extract CFBundleVersion raw -o - Info.plist)"
mkdir -p build
# Keep the candidate directly under build/ for replace-running and panel review.
dest="$PWD/build/$version-beta.$number.$(uuidgen).noindex"
mkdir -m 700 "$dest"
printf 'Candidate directory: %s\n' "$dest"
mkdir "$dest/verified"
if [[ -f "docs/BETA-$version.md" ]]; then
  mkdir "$dest/docs"
  cp "docs/BETA-$version.md" docs/五分钟真机验收.md "$dest/docs/"
fi
cp -R Info.plist MixGlide.entitlements MixGlide.xcconfig Sources Tests Resources scripts Tools "$dest/verified/"
mkdir "$dest/verified/MixGlide.xcodeproj"
cp -R MixGlide.xcodeproj/project.pbxproj MixGlide.xcodeproj/xcshareddata "$dest/verified/MixGlide.xcodeproj/"
pins=MixGlide.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$dest/verified/$pins"
cp "$pins/Package.resolved" "$dest/verified/$pins/"
cd "$dest/verified"
./scripts/check.sh 2>&1 | tee check.log
./Tests/run-headless-acceptance.sh 2>&1 | tee acceptance.log
if [[ "${1:-}" == --live-readonly ]]; then
  ./Tests/run-live-readonly.sh 2>&1 | tee live.log
fi
./scripts/build-fixtures.sh 2>&1 | tee fixtures.log
for name in "Tone A" "Tone B"; do
  codesign --verify --deep --strict "build/local.noindex/$name.app"
  ditto "build/local.noindex/$name.app" "$dest/$name.app"
done
app=build/local.noindex/MixGlide.app
[[ ! -e "$app/Contents/MacOS/MixGlide.dSYM" ]]
ditto "$app" "$dest/MixGlide.app"
cd "$dest"
archive="MixGlide-$version-beta.$number-arm64.zip"
ditto -c -k --keepParent --norsrc MixGlide.app "$archive"
ditto -x -k "$archive" verified/unpacked
codesign --verify --deep --strict verified/unpacked/MixGlide.app
diff -qr MixGlide.app verified/unpacked/MixGlide.app
verified/unpacked/MixGlide.app/Contents/MacOS/MixGlide --self-test
shasum -a 256 "$archive" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
printf 'Local candidate: %s/%s\n' "$dest" "$archive"
