#!/bin/zsh
# The shared scheme's Build action produces a Debug app. Never launch it here.
set -euo pipefail

if [[ "${CI_XCODEBUILD_ACTION:-build}" != build || "${CI_XCODE_SCHEME:-MixGlide}" != MixGlide ]]; then
  exit 0
fi
if [[ "${CI_XCODEBUILD_EXIT_CODE:-0}" != 0 ]]; then
  echo "Skipping offline checks because xcodebuild failed." >&2
  exit "$CI_XCODEBUILD_EXIT_CODE"
fi

cd "${CI_PRIMARY_REPOSITORY_PATH:-${0:A:h:h}}"
app="${CI_DERIVED_DATA_PATH:?Set CI_DERIVED_DATA_PATH to the build's DerivedData directory}/Build/Products/Debug/MixGlide.app"
python3 scripts/audit-bundle.py --debug "$app"
./scripts/check-localization.sh --resources-only "$app"
./Tests/run-offline-checks.sh
echo "PASS: MixGlide CI completed without launching the app or playing audio."
