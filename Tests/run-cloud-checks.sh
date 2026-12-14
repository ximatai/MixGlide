#!/bin/zsh
# Local fixtures only. No Keychain, production account or network access.
set -euo pipefail
cd "${0:a:h:h}"
work="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-cloud.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{scripts,docs,bin,build/distribution}
cp scripts/package-release.sh "$work/original"
cp scripts/cloud-{release,sign}.sh scripts/updates.plist "$work/scripts/"
cp Info.plist "$work/"
cd "$work"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
echo notes >"docs/RELEASE-$version.md"
export GITHUB_REPOSITORY=ximatai/MixGlide GITHUB_REF="refs/tags/v$version" GITHUB_EVENT_NAME=push
export GITHUB_SHA=abc123 RUNNER_ENVIRONMENT=github-hosted RUNNER_OS=macOS SIGNING_TEAM=TESTDEMO12
export RELEASE_TAG="v$version" RUNNER_TEMP="$work" PATH="$work/bin:$PATH"
unset GH_TOKEN GITHUB_TOKEN
cat > bin/gh <<'MOCK'
#!/bin/zsh
set -eu
case "$1 $2" in
  "api repos/ximatai/MixGlide/releases?"*) [[ -z "${LIST_ERROR:-}" ]] || exit 1; echo "${EXISTING:-}" ;;
  "api repos/ximatai/MixGlide/commits/main") echo "${TIP:-$GITHUB_SHA}" ;;
  "api repos/ximatai/MixGlide/actions/"*) echo "${RESULT:-success}" ;;
  "api repos/ximatai/MixGlide/commits/refs"*) [[ -z "${MISSING:-}" ]] || exit 1; echo "${TARGET:-$GITHUB_SHA}" ;;
  "release create") [[ "$*" == *"--verify-tag --draft"* && -f verified ]]; touch drafted ;;
  *) exit 2 ;;
esac
MOCK
echo '#!/bin/zsh
echo abc123' >bin/git
echo '#!/bin/zsh
[[ -z "${BAD_FEED:-}" ]] || exit 1
touch verified' >bin/swift
echo '#!/bin/zsh
exit 0' >bin/curl
echo '#!/bin/zsh
[[ -z "${BAD_DMG:-}" ]]' >scripts/verify-dmg.sh
echo '#!/bin/zsh
if [[ "$1" == delete-keychain ]]; then touch cleaned; fi' >bin/security
echo '#!/bin/zsh
[[ "$*" == *"--validate"* ]]' >bin/xcrun
echo '#!/bin/zsh
[[ "$1" == --cloud && "$2" == TESTDEMO12 && -z "${API_KEY_BASE64:-}" && -z "${P12_PASSWORD:-}" ]] || exit 1
[[ -z "${FAIL_SIGN:-}" ]] || exit 1
touch signed' >scripts/package-release.sh
chmod +x bin/* scripts/*.sh
function reject {
  if env "$@" ./scripts/cloud-release.sh draft >/dev/null 2>&1; then
    print -u2 "Unexpected success: $*"; exit 1
  fi
  [[ ! -e drafted ]] || exit 1
}
./scripts/cloud-release.sh check
reject GITHUB_REF=refs/heads/test
reject GITHUB_EVENT_NAME=pull_request
reject RUNNER_ENVIRONMENT=self-hosted
reject RELEASE_TAG=v0.0.0
reject TIP=changed
reject RESULT=failure
reject EXISTING="$RELEASE_TAG"
reject LIST_ERROR=1
if EXISTING="$RELEASE_TAG" ./scripts/cloud-release.sh check >/dev/null 2>&1; then exit 1; fi
reject BAD_FEED=1
reject BAD_DMG=1
reject TARGET=changed
reject MISSING=1
reject GITHUB_EVENT_NAME=workflow_dispatch
./scripts/cloud-release.sh draft
[[ -f drafted ]]
P12_BASE64=YQ== P12_PASSWORD=fixture API_KEY_BASE64=Yg== API_KEY_ID=test API_ISSUER=test ./scripts/cloud-sign.sh
[[ -f signed && -f cleaned ]]
mv cleaned cleaned-on-success
if FAIL_SIGN=1 P12_BASE64=YQ== P12_PASSWORD=fixture API_KEY_BASE64=Yg== API_KEY_ID=test API_ISSUER=test ./scripts/cloud-sign.sh; then exit 1; fi
[[ -f cleaned ]]
print 'PASS: simulated cloud release, signing cleanup, duplicate preflight and thirteen rejection cases'

# Exercise the actual packaging loop without signing or submitting an image.
cp original scripts/package-release.sh
rmdir build/distribution
touch LICENSE
echo '#!/bin/zsh
[[ "$1" != status ]] || exit 0
echo abc123' > bin/git
echo '#!/bin/zsh
echo "1) 0123456789012345678901234567890123456789 \"Developer ID Application: Fixture (TESTDEMO12)\""' > bin/security
for tool in python3 ditto codesign sleep scripts/sign-distribution.sh; do
  [[ "$tool" == scripts/* ]] || tool="bin/$tool"
  printf '#!/bin/zsh\nexit 0\n' > "$tool"
done
echo '#!/bin/zsh
if [[ "$1" == create ]]; then touch "${@[-1]}"; fi' > bin/hdiutil
cat > bin/xcrun <<'MOCK'
#!/bin/zsh
[[ "$1" == notarytool ]] || exit 0
if [[ "$3" == *.dmg ]]; then
  echo attempt >> attempts
  if [[ "$CASE" == pending ]]; then echo '{"id":"pending"}'; exit 1; fi
  if [[ "$CASE" == invalid || $(wc -l < attempts) -eq 1 ]]; then
    echo "must be a zip archive (.zip), flat installer package (.pkg), or UDIF disk image" >&2
    exit 64
  fi
fi
echo '{"status":"Accepted"}'
MOCK
chmod +x bin/* scripts/*.sh
for scenario in pending invalid recovered; do
  : > attempts
  if CASE="$scenario" ./scripts/package-release.sh --cloud "$SIGNING_TEAM" fixture >log 2>&1; then
    [[ "$scenario" == recovered ]] || exit 1
  else
    [[ "$scenario" != recovered ]] || { cat log; exit 1; }
  fi
  case "$scenario" in
    pending) expected=1 ;;
    invalid) expected=3 ;;
    recovered) expected=2 ;;
  esac
  [[ $(wc -l < attempts) -eq $expected ]] || { cat log; exit 1; }
done
print 'PASS: local DMG rejection recovery, bounded retries and ambiguous submission stop'
