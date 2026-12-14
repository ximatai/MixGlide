#!/bin/zsh
# Each invocation gets only the credentials needed for its own step.
set -euo pipefail
cd "${0:a:h:h}"
fail() { print -u2 -- "$1"; exit 1; }
repo=ximatai/MixGlide
[[ "$GITHUB_REPOSITORY" == "$repo" && "$GITHUB_REF" == "refs/tags/$RELEASE_TAG" &&
   "$GITHUB_EVENT_NAME" == push && "$RUNNER_ENVIRONMENT" == github-hosted ]] ||
  fail "Push a release tag on a GitHub-hosted runner"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$RELEASE_TAG" == "v$version" &&
   "$GITHUB_SHA" == "$(git rev-parse HEAD)" && -s "docs/RELEASE-$version.md" ]] ||
  fail "Check tag, checkout and versioned release notes"
base="repos/$repo"
function check_main {
  [[ "$(gh api "$base/commits/refs%2Ftags%2F$RELEASE_TAG" --jq .sha)" == "$GITHUB_SHA" ]] || fail "Missing or conflicting tag"
  [[ "$(gh api "$base/commits/main" --jq .sha)" == "$GITHUB_SHA" ]] || fail "main moved"
  [[ "$(gh api "$base/actions/workflows/ci.yml/runs?head_sha=$GITHUB_SHA&event=push&branch=main" --jq '.workflow_runs[0].conclusion')" == success ]] || fail "Wait for main CI"
}
function check_unused_version {
  # The production job can see drafts. Do not resubmit to Apple on a retry.
  local tags
  tags="$(gh api "$base/releases?per_page=100" --paginate --jq '.[].tag_name')"
  if grep -Fxq "$RELEASE_TAG" <<< "$tags"; then
    fail "Release already exists. Resume its verification instead of signing again."
  fi
}
case "$1" in
  check|draft) ;;
  *) fail "Expected check or draft" ;;
esac
check_main
check_unused_version
[[ "$1" == draft ]] || exit 0
out="$PWD/build/distribution"
image="MixGlide-$version-arm64.dmg"
./scripts/verify-dmg.sh "$out/$image" "$SIGNING_TEAM"
# Cloud releases follow the initial manual feed. Never treat a fetch error as a first rollout.
curl --proto '=https' -fsS --retry 3 -H 'Cache-Control: no-cache' \
  "$(plutil -extract SUFeedURL raw scripts/updates.plist)" -o "$RUNNER_TEMP/previous.xml"
swift scripts/verify-appcast.swift "$out" "$RUNNER_TEMP/previous.xml"
check_main
check_unused_version
gh release create "$RELEASE_TAG" --repo "$repo" --verify-tag --draft \
  --target "$GITHUB_SHA" --title "MixGlide $version" --notes-file "docs/RELEASE-$version.md" \
  "$out/$image" "$out/SHA256SUMS" "$out/appcast.xml"
