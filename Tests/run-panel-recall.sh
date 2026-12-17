#!/bin/zsh
# Interactive only. Uses an isolated preferences domain and a temporary global F19 chord.
set -euo pipefail
cd "${0:A:h:h}"
work="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-recall.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 \
  Sources/{MixerStatusPanel,MixerHoverFeedback,MixerWindow,Localization,StartupOptions}.swift Tests/PanelRecallChecks.swift -o "$work/probe"
cd "$work"
./probe
