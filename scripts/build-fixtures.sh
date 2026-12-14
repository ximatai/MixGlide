#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p build/local.noindex
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx26.0 -O Tools/ToneSource.swift -framework SwiftUI -framework AVFoundation -o build/local.noindex/ToneSource
for suffix in a b; do
  APP="build/local.noindex/Tone ${suffix:u}.app"
  mkdir -p "$APP/Contents/MacOS"
  cp build/local.noindex/ToneSource "$APP/Contents/MacOS/ToneSource"
  cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ToneSource</string><key>CFBundleIdentifier</key><string>local.appmixer.tone.${suffix}</string><key>CFBundleName</key><string>Tone ${suffix:u}</string><key>CFBundlePackageType</key><string>APPL</string><key>LSMinimumSystemVersion</key><string>26.0</string></dict></plist>
PLIST
  codesign --force --sign - "$APP"
done
printf 'Built optional Tone A.app / Tone B.app; not launched.\n'
