#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
./scripts/build.sh
build/local.noindex/MixGlide.app/Contents/MacOS/MixGlide --self-test
plutil -lint build/local.noindex/MixGlide.app/Contents/Info.plist
codesign --verify --deep --strict --verbose=2 build/local.noindex/MixGlide.app
file build/local.noindex/MixGlide.app/Contents/MacOS/MixGlide
