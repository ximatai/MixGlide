#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if [[ $# -ne 2 ]]; then
  print 'Usage: ./scripts/profile-idle.sh MIXGLIDE_PID OUTPUT_DIRECTORY (processing off, panel closed)'
  exit 2
fi
TARGET_PID="$1"
DEST="$2"
mkdir -p "$DEST"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-profile.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
python3 scripts/measure-idle.py "$TARGET_PID" 20 > "$DEST/idle.json"
xcrun xctrace record --template 'Time Profiler' --attach "$TARGET_PID" --time-limit 8s --output "$SCRATCH/cpu.trace"
xcrun xctrace export --input "$SCRATCH/cpu.trace" --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' --output "$DEST/time-profile.xml"
xcrun xctrace record --template SwiftUI --attach "$TARGET_PID" --time-limit 8s --output "$SCRATCH/ui.trace"
xcrun xctrace export --input "$SCRATCH/ui.trace" --xpath '/trace-toc/run[@number="1"]/data/table[@schema="swiftui-updates"]' --output "$DEST/swiftui-updates.xml"
print 'Saved selected tables only; full traces with process environments were removed.'
