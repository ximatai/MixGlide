#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p build
SDK="$(xcrun --sdk macosx --show-sdk-path)"
# Stage a clean package so old catalog files and debug symbols cannot ship.
stage="$(mktemp -d "$ROOT/build/.appmixer.XXXXXX")"
cleanup_build_stage() {
  if [[ -d "$stage/previous.app" && ! -e build/AppMixer.app ]]; then
    mv "$stage/previous.app" build/AppMixer.app || return 1
  fi
  rm -rf "$stage"
}
trap cleanup_build_stage EXIT
app="$stage/AppMixer.app"
mkdir -p "$app/Contents/MacOS"
xcrun clang -arch arm64 -mmacosx-version-min=26.0 -isysroot "$SDK" -std=c11 -O2 -Wall -Wextra -Wno-unused-parameter -c Sources/AudioDSP.c -o build/AudioDSP.o
xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 -sdk "$SDK" -O -g -import-objc-header Sources/Bridging.h Sources/*.swift build/AudioDSP.o -framework CoreAudio -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement -o "$app"/Contents/MacOS/AppMixer
cp Info.plist "$app"/Contents/Info.plist
mkdir -p "$app"/Contents/Resources
for catalog in Resources/*.xcstrings; do
  xcrun xcstringstool compile "$catalog" --output-directory "$app"/Contents/Resources
done
if [[ -d "$app/Contents/MacOS/AppMixer.dSYM" ]]; then
  mv "$app/Contents/MacOS/AppMixer.dSYM" "$stage/AppMixer.dSYM"
fi
codesign --force --sign - --identifier local.appmixer.prototype "$app"
codesign --verify --strict "$app"
if ps -axo comm= | grep -Fx "$ROOT/build/AppMixer.app/Contents/MacOS/AppMixer" >/dev/null; then
  printf 'AppMixer is running at the build destination. Use ./scripts/build-beta.sh for an isolated package.\n' >&2
  exit 1
fi
if [[ -d build/AppMixer.app ]]; then
  mv build/AppMixer.app "$stage/previous.app"
fi
mv "$app" build/AppMixer.app
if [[ -d "$stage/AppMixer.dSYM" ]]; then
  ditto "$stage/AppMixer.dSYM" build/AppMixer.dSYM
fi
printf 'Built %s/build/AppMixer.app\n' "$ROOT"
