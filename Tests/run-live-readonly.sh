#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/appmixer-readonly.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
sources=(Sources/*.swift)
sources=("${(@)sources:#Sources/AppMixer.swift}")
xcrun clang -arch arm64 -mmacosx-version-min=26.0 -std=c11 -O2 -c Sources/AudioDSP.c -o "$scratch/dsp.o"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 -import-objc-header Sources/Bridging.h \
  "${sources[@]}" Tests/LiveReadOnly.swift "$scratch/dsp.o" -framework AppKit -framework CoreAudio \
  -framework SwiftUI -framework Carbon -framework ServiceManagement -o "$scratch/live-check"
"$scratch/live-check"
