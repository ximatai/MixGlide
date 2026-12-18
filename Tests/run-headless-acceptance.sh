#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
app=build/local.noindex/MixGlide.app
binary="$app/Contents/MacOS/MixGlide"
info="$app/Contents/Info.plist"

require_plist_value() {
    local key="$1" expected="$2" actual
    actual="$(plutil -extract "$key" raw -o - "$info")"
    if [[ "$actual" != "$expected" ]]; then
        printf 'FAIL: bundle %s is %s, expected %s\n' "$key" "$actual" "$expected" >&2
        return 1
    fi
}

if [[ ! -x "$binary" ]]; then
    printf 'FAIL: build/local.noindex/MixGlide.app is missing. Run ./scripts/build.sh first.\n' >&2
    exit 1
fi

plutil -lint "$info"
python3 scripts/audit-bundle.py --beta "$app"
require_plist_value CFBundleExecutable MixGlide
require_plist_value CFBundlePackageType APPL
require_plist_value CFBundleDevelopmentRegion en
require_plist_value LSUIElement true
require_plist_value LSMinimumSystemVersion 26.0
for key in CFBundleShortVersionString CFBundleVersion; do
    require_plist_value "$key" "$(plutil -extract "$key" raw -o - Info.plist)"
done
minos="$(xcrun vtool -arch arm64 -show-build "$binary" | awk '$1 == "minos" { print $2 }')"
if [[ "$minos" != 26.0 ]]; then
    printf 'FAIL: arm64 executable deployment target is %s, expected 26.0\n' "$minos" >&2
    exit 1
fi

# An older executable could ignore the flag and enter the app's normal startup.
if ! /usr/bin/strings -a "$binary" | /usr/bin/grep -Fx -- '--acceptance-check' >/dev/null; then
    printf 'FAIL: bundled executable lacks --acceptance-check. Rebuild before running diagnostics.\n' >&2
    exit 1
fi

printf 'PASS: signed menu-bar bundle, current version, arm64, macOS 26.0 minimum\n'
python3 - "$binary" <<'PY'
import json
import re
import subprocess
import sys

binary = sys.argv[1]
permission_patterns = {
    "en": (
        r"\bsystem\s+audio\b",
        r"\b(?:permission|access|authori[sz]ation)\b",
        r"\b(?:deny|denied|declined|refused|not\s+(?:been\s+)?(?:granted|authori[sz]ed|allowed|permitted))\b",
    ),
    "zh-Hans": (
        r"系统音频",
        r"权限|授权|访问",
        r"拒绝|未(?:授予|授权|允许|获准|获(?:得)?)|没有|不允许",
    ),
}

for language, patterns in permission_patterns.items():
    result = subprocess.run(
        [binary, "--acceptance-check", "-AppleLanguages", f"({language})"],
        check=True,
        capture_output=True,
        text=True,
        timeout=10,
    )
    lines = result.stdout.splitlines()
    if len(lines) != 1:
        raise SystemExit(f"{language}: expected one JSON diagnostic line, got {lines!r}")
    report = json.loads(lines[0])
    if not isinstance(report, dict):
        raise SystemExit(f"{language}: expected a JSON object, got {report!r}")
    for key in ("missingExplicitWaits", "duplexCandidateEligible", "unverifiedDuplexRejected"):
        if report.get(key) is not True:
            raise SystemExit(f"{language}: expected {key}=true, got {report!r}")
    message = report.get("permissionDenied")
    if not isinstance(message, str) or not all(re.search(pattern, message, re.IGNORECASE) for pattern in patterns):
        raise SystemExit(f"{language}: expected a localized system audio permission refusal, got {message!r}")
    print(f"PASS {language}: permission refusal text, missing explicit output waits, duplex candidate eligible, unverified input rejected")
PY

"$binary" --self-test
./Tests/run-offline-checks.sh
./scripts/check-localization.sh
printf 'PASS: headless acceptance. No OS prompt, physical audio, or menu-bar UI was exercised.\n'
