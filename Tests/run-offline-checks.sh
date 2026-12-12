#!/bin/zsh
# Shared by the local beta acceptance suite and Xcode Cloud. No app or devices required.
set -euo pipefail
cd "$(dirname "$0")/.."
./Tests/run-route-dsp.sh
./Tests/run-system-output.sh
./Tests/run-startup-options.sh
