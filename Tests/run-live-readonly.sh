#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/appmixer-readonly.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
entry=Tests/LiveReadOnly.swift
if [[ "${1:-}" == --performance ]]; then
  entry=Tests/PanelPerformance.swift
elif (( $# != 0 )); then
  echo "Usage: $0 [--performance]" >&2
  exit 2
fi
sources=(Sources/*.swift)
sources=("${(@)sources:#Sources/AppMixer.swift}")
xcrun clang -arch arm64 -mmacosx-version-min=26.0 -std=c11 -O2 -c Sources/AudioDSP.c -o "$scratch/dsp.o"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 -import-objc-header Sources/Bridging.h \
  "${sources[@]}" "$entry" "$scratch/dsp.o" -framework AppKit -framework CoreAudio \
  -framework SwiftUI -framework Carbon -framework ServiceManagement -o "$scratch/live-check"
"$scratch/live-check"
