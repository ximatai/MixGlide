#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-startup-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 \
    Sources/StartupOptions.swift Sources/Localization.swift Tests/StartupOptionsChecks.swift \
    -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement \
    -o "$test_dir/startup-options-checks"
"$test_dir/startup-options-checks"
