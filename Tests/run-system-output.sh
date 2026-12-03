#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/appmixer-system-output.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0   Sources/SystemOutputModel.swift Tests/SystemOutputChecks.swift -o "$test_dir/system-output-checks"
"$test_dir/system-output-checks"
