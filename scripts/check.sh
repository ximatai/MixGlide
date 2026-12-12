#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
./scripts/build.sh
build/MixGlide.app/Contents/MacOS/MixGlide --self-test
plutil -lint build/MixGlide.app/Contents/Info.plist
codesign --verify --deep --strict --verbose=2 build/MixGlide.app
file build/MixGlide.app/Contents/MacOS/MixGlide
