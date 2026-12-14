#!/bin/zsh
# Exercise the publication gate with a private copy of the verifier, a fake
# draft and a mock CLI. No GitHub account, actual uploads or signing needed.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -I Tests/NotarizationChecks.py
fixture="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-dispatch.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/scripts" "$fixture/bin"
cp scripts/updates.plist scripts/verify-release.sh "$fixture/scripts/"
cp Info.plist "$fixture/"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
export GITHUB_REPOSITORY=ximatai/MixGlide GITHUB_REF="refs/tags/v$version" GITHUB_EVENT_NAME=push
export SIGNING_TEAM=TESTDEMO12 RELEASE_TAG="v$version" GITHUB_SHA=abcd1234 PUBLISH=false
export FIXTURE="$fixture" RUNNER_TEMP="$fixture" PATH="$fixture/bin:$PATH"
unset GH_TOKEN GITHUB_TOKEN
cat > "$fixture/bin/git" <<'MOCK'
#!/bin/zsh
[[ "$*" == "rev-parse HEAD" ]] || exit 1
print "$GITHUB_SHA"
MOCK
cat > "$fixture/scripts/verify-dmg.sh" <<'MOCK'
#!/bin/zsh
[[ "$2" == TESTDEMO12 && "$TEST_CASE" != bad_signature ]] || exit 1
touch "$FIXTURE/verified"
MOCK
echo '#!/bin/zsh
[[ "$TEST_CASE" != unavailable ]]' > "$fixture/bin/curl"
cat > "$fixture/bin/swift" <<'MOCK'
#!/bin/zsh
[[ "$1" == scripts/verify-appcast.swift && -f "$2/appcast.xml" && "$TEST_CASE" != bad_feed ]] || exit 1
MOCK
cat > "$fixture/bin/gh" <<'MOCK'
#!/bin/zsh
set -eu
case "$1 $2" in
  "api --method")
    expected=true
    if [[ "$TEST_CASE" == stable ]]; then expected=false; fi
    [[ "$*" == *"PATCH repos/ximatai/MixGlide/releases/125 -F draft=false -F prerelease=$expected"* && -e "$FIXTURE/verified" ]]
    touch "$FIXTURE/published" ;;
  "api repos/ximatai/MixGlide/commits/"*)
    if [[ "$TEST_CASE" == changed && -e "$FIXTURE/verified" ]]; then echo different; else echo "$GITHUB_SHA"; fi ;;
  "api repos/ximatai/MixGlide/actions/"*)
    if [[ "$TEST_CASE" == failed_ci ]]; then echo failure; else echo success; fi ;;
  "release view")
    id=125
    preview=true
    body=reviewed
    target="$GITHUB_SHA"
    if [[ "$TEST_CASE" == stable || "$TEST_CASE" == wrong_target ]]; then preview=false; fi
    if [[ "$TEST_CASE" == wrong_target ]]; then target=other; fi
    if [[ "$TEST_CASE" == swapped && -e "$FIXTURE/verified" ]]; then id=126; fi
    if [[ "$TEST_CASE" == changed_channel && -e "$FIXTURE/verified" ]]; then preview=false; fi
    if [[ "$TEST_CASE" == changed_notes && -e "$FIXTURE/verified" ]]; then body=changed; fi
    digest="$(printf abc | shasum -a 256 | awk '{print $1}')"
    jq -n --arg target "$target" --arg tag "$RELEASE_TAG" --argjson id "$id" --arg d "sha256:$digest" --arg test "$TEST_CASE" \
      --argjson preview "$preview" --arg body "$body" '
      {databaseId:$id, targetCommitish:$target, tagName:$tag, isDraft:($test!="not_draft"), isPrerelease:$preview, body:$body,
       assets: (["MixGlide-"+($tag|ltrimstr("v"))+"-arm64.dmg", "SHA256SUMS"] +
       (if $test=="missing_feed" then [] else ["appcast.xml"] end) +
       (if $test=="extra" then ["other"] else [] end) | map({name:., state:"uploaded", digest:$d}))}' ;;
  "release download")
    while [[ "$1" != --dir ]]; do shift; done
    printf abc > "$2/MixGlide-${RELEASE_TAG#v}-arm64.dmg"
    printf abc > "$2/SHA256SUMS"
    printf abc > "$2/appcast.xml"
    if [[ "$TEST_CASE" == tamper ]]; then printf changed >> "$2/SHA256SUMS"; fi ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$fixture/bin/"* "$fixture/scripts/"*.sh
export TEST_CASE=success
"$fixture/scripts/verify-release.sh"
[[ -e "$fixture/verified" && ! -e "$fixture/published" ]]
for TEST_CASE in success wrong_target; do
  if EXPECT_STABLE=1 "$fixture/scripts/verify-release.sh" >/dev/null 2>&1; then exit 1; fi
done
TEST_CASE=stable EXPECT_STABLE=1 "$fixture/scripts/verify-release.sh"
export PUBLISH=true
for TEST_CASE in success stable; do
  rm -f "$fixture/verified"
  "$fixture/scripts/verify-release.sh"
  [[ -e "$fixture/published" ]]
  rm "$fixture/published"
done
for TEST_CASE in unavailable failed_ci not_draft tamper bad_signature missing_feed bad_feed extra swapped changed changed_channel changed_notes; do
  rm -f "$fixture/verified"
  if "$fixture/scripts/verify-release.sh" >/dev/null 2>&1 || [[ -e "$fixture/published" ]]; then
    print -u2 "Unexpected success for $TEST_CASE"
    exit 1
  fi
  if [[ "$TEST_CASE" == bad_feed && -e "$fixture/verified" ]]; then
    print -u2 "The disk image was opened before verifying the signed feed"
    exit 1
  fi
done
print "PASS: simulated verification, preview and stable publication, and twelve publication blockers"
