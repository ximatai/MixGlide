#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p build/local.noindex
# Stage a clean package so old catalog files and debug symbols cannot ship.
stage="$(mktemp -d "$ROOT/build/local.noindex/.mixglide.XXXXXX")"
cleanup_build_stage() {
  if [[ -d "$stage/previous.app" && ! -e build/local.noindex/MixGlide.app ]]; then
    mv "$stage/previous.app" build/local.noindex/MixGlide.app || return 1
  fi
  rm -rf "$stage"
}
trap cleanup_build_stage EXIT
# Build the real target. Only the isolated beta includes the local review,
# preference handoff and offline test commands. Never provision an account here.
xcodebuild -quiet -onlyUsePackageVersionsFromResolvedFile -project MixGlide.xcodeproj -scheme MixGlide \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$stage/DerivedData" -jobs 4 \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  OTHER_LDFLAGS='$(inherited) -Wl,-dead_strip_dylibs' \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=LOCAL_BETA \
  COMPILER_INDEX_STORE_ENABLE=NO build
products="$stage/DerivedData/Build/Products/Release"
app="$products/MixGlide.app"
# LOCAL_BETA never starts the public updater. Omit the unused ad-hoc
# framework so the local app can keep Hardened Runtime library validation.
if otool -L "$app/Contents/MacOS/MixGlide" | grep -F Sparkle.framework >/dev/null; then
  print -u2 "Unexpected Sparkle dependency in local beta"
  exit 1
fi
rm -rf "$app/Contents/Frameworks/Sparkle.framework"
# Xcode disables hardened runtime with ad-hoc signing. Use the production
# entitlement allowlist and exercise the same runtime locally.
codesign --force --sign - --options runtime --entitlements MixGlide.entitlements "$app"
codesign --verify --strict "$app"
if ps -axo comm= | grep -Fx "$ROOT/build/local.noindex/MixGlide.app/Contents/MacOS/MixGlide" >/dev/null; then
  printf 'MixGlide is running at the build destination. Use ./scripts/build-beta.sh for an isolated package.\n' >&2
  exit 1
fi
if [[ -d build/local.noindex/MixGlide.app ]]; then
  mv build/local.noindex/MixGlide.app "$stage/previous.app"
fi
mv "$app" build/local.noindex/MixGlide.app
if [[ -d "$products/MixGlide.app.dSYM" ]]; then
  ditto "$products/MixGlide.app.dSYM" build/local.noindex/MixGlide.dSYM
fi
printf 'Built %s/build/local.noindex/MixGlide.app\n' "$ROOT"
