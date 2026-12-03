#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
./scripts/build.sh
build/AppMixer.app/Contents/MacOS/AppMixer --self-test
plutil -lint build/AppMixer.app/Contents/Info.plist
codesign --verify --deep --strict --verbose=2 build/AppMixer.app
file build/AppMixer.app/Contents/MacOS/AppMixer
