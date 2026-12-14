#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-readonly.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
entry=Tests/LiveReadOnly.swift
if [[ "${1:-}" == --performance ]]; then
  entry=Tests/PanelPerformance.swift
elif (( $# != 0 )); then
  echo "Usage: $0 [--performance]" >&2
  exit 2
fi
if [[ "$entry" == Tests/LiveReadOnly.swift && -x build/local.noindex/MixGlide.app/Contents/MacOS/MixGlide ]]; then
  python3 scripts/audit-bundle.py --beta build/local.noindex/MixGlide.app
  # Inspect the actual sandboxed app before the isolated model and panel checks.
  # Filter identifiers before logging anything.
  build/local.noindex/MixGlide.app/Contents/MacOS/MixGlide --inventory | awk '
    /^Default output ID: / { output = $4 + 0 }
    /^OUTPUT id=/ { devices++ }
    /^APP bundle=/ { apps++ }
    /^ERROR:/ { failed++ }
    END {
      if (failed || !output || !devices) { print "FAIL: sandbox inventory"; exit 1 }
      print "PASS: sandbox discovery, outputs=" devices ", apps=" apps+0
    }'
fi
sources=(Sources/*.swift)
sources=("${(@)sources:#Sources/MixGlide.swift}")
xcrun clang -arch arm64 -mmacosx-version-min=26.0 -std=c11 -O2 -c Sources/AudioDSP.c -o "$scratch/dsp.o"
xcrun swiftc -D LOCAL_BETA -swift-version 6 -target arm64-apple-macosx26.0 -import-objc-header Sources/Bridging.h \
  "${sources[@]}" "$entry" "$scratch/dsp.o" -framework AppKit -framework CoreAudio \
  -framework SwiftUI -framework Carbon -framework ServiceManagement -o "$scratch/live-check"
"$scratch/live-check"
