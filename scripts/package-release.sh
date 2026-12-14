#!/bin/zsh
# A test image never uses a developer account. Signing and notarization are
# explicit local operations, and never write credentials to the checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
die() { print -u2 -- "$1"; exit 1; }
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
method="${1:-}"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "Unexpected marketing version"
if [[ $# == 2 && "$1" == --test-dmg ]]; then
  archive="$2"
  name="MixGlide-$version-arm64-LOCAL-ONLY"
  verification=--test-dmg
  team=""
elif [[ ( $# == 3 && ( "$method" == --notarize || "$method" == --cloud ) && -n "${3:-}" ) ||
        ( $# == 2 && "$method" == --notarize-asc ) ]]; then
  team="$2"
  [[ "$team" =~ '^[A-Z0-9]{10}$' ]] || die "Expected a ten-character Apple team ID"
  verification="$team"
  profile="${3:-}"
  name="MixGlide-$version-arm64"
  [[ -z "$(git status --porcelain)" ]] || die "Use a clean checkout of v$version"
  revision="$(git rev-parse HEAD)"
  if [[ "$method" == --cloud ]]; then
    [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${GITHUB_SHA:-}" == "$revision" &&
       "${RELEASE_TAG:-}" == "v$version" && "${GITHUB_REF:-}" == "refs/tags/$RELEASE_TAG" ]] || die "Wrong cloud release"
  else
    [[ "$(git rev-parse --verify "refs/tags/v$version^{commit}")" == "$revision" ]] || die "HEAD must match v$version"
  fi
  identities="$(security find-identity -v -p codesigning | awk -v team="$team" '/"Developer ID Application: / && index($0, "(" team ")") {print $2}')"
  [[ "$identities" =~ '^[0-9A-Fa-f]{40}$' ]] || die "Expected exactly one valid Developer ID Application identity for the selected team"
  identity="$identities"
else
  die "Usage: $0 --test-dmg ARCHIVE | --notarize TEAM_ID KEYCHAIN_PROFILE | --notarize-asc TEAM_ID"
fi

mkdir -p build
out="$(mktemp -d "$PWD/build/package.XXXXXX")"
print "Package directory: $out"
stage="$out/stage.noindex"
mkdir "$stage"
app="$stage/MixGlide.app"
dmg="$out/$name.dmg"

notarize() {
  local submission="$1" result="$out/$2.json"
  if [[ "$method" == --notarize-asc ]]; then
    python3 scripts/notarize-asc.py "$identity" "$submission" "$result" || die "ASC notarization failed"
    return
  fi
  local -a auth=(--keychain-profile "$profile")
  if [[ "$method" == --cloud ]]; then
    auth=(--keychain-profile mixglide-ci --keychain "$profile")
  fi
  local rc
  if xcrun notarytool submit "$submission" "${auth[@]}" --wait --timeout 45m --output-format json > "$result" 2> "$result.err"; then
    :
  else
    rc=$?
    cat "$result.err" >&2
    # Only this local format rejection is known to precede submission.
    if [[ "$2" == image && $rc == 64 && ! -s "$result" ]] &&
       grep -q 'must be a zip archive .*UDIF disk image' "$result.err"; then
      return 64
    fi
    die "Notarization command failed ($rc). Check Apple submission history before retrying."
  fi
  [[ "$(plutil -extract status raw "$result")" == Accepted ]] || die "Notarization failed. See $result"
}

if [[ "$method" == --cloud ]]; then
  archive="$PWD/build/input/MixGlide.xcarchive"
elif [[ -n "$team" ]]; then
  # Xcode's synchronized source folders must not include ignored local files.
  mkdir "$out/source"
  git archive "$revision" | tar -xf - -C "$out/source"
  (cd "$out/source"; ./Tests/run-offline-checks.sh; ./scripts/check-archive.sh)
  archives=("$out"/source/build/release.*/MixGlide.xcarchive)
  (( ${#archives} == 1 )) || die "Expected a single archive"
  archive="$archives[1]"
  tools="${archive:h}/sparkle-bin"
  [[ "$("$tools/generate_keys" --account com.aruistar.mixglide -p)" == \
     "$(plutil -extract SUPublicEDKey raw scripts/updates.plist)" ]] || die "Sparkle signing key does not match the pinned public key"
fi
sourceApp="$archive/Products/Applications/MixGlide.app"
python3 scripts/audit-bundle.py "$sourceApp"
ditto "$sourceApp" "$app"
cp LICENSE "$stage/LICENSE.txt"
ln -s /Applications "$stage/Applications"
if [[ -n "$team" ]]; then
  ./scripts/sign-distribution.sh "$app" "$identity"
  python3 scripts/audit-bundle.py --developer-id "$team" "$app"
  ditto -c -k --keepParent --norsrc "$app" "$out/application.zip"
  notarize "$out/application.zip" application
  xcrun stapler staple "$app"
fi
for attempt in 1 2 3; do
  hdiutil create -ov -quiet -fs HFS+ -format UDZO -srcfolder "$stage" -volname MixGlide "$dmg"
  [[ -n "$team" ]] || break
  codesign --sign "$identity" --timestamp "$dmg"
  codesign --verify --strict "$dmg"
  if hdiutil verify "$dmg"; then
    if notarize "$dmg" image; then
      xcrun stapler staple "$dmg"
      break
    else
      [[ $? == 64 ]] || die "Image notarization failed"
    fi
  fi
  (( attempt < 3 )) || die "Disk image validation failed after three attempts"
  print -u2 "Rebuilding disk image after local validation failure (attempt $attempt)"
  sleep 3
done
(cd "$out"; shasum -a 256 "$name.dmg" > SHA256SUMS)
./scripts/verify-dmg.sh "$dmg" "$verification"
if [[ "$method" == --cloud ]]; then
  mkdir build/distribution
  cp "$dmg" "$out/SHA256SUMS" build/distribution/
elif [[ -n "$team" ]]; then
  ./scripts/generate-appcast.sh "$tools" "$out"
fi
print "Verified $dmg"
