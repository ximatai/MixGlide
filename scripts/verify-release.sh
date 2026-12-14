#!/bin/zsh
# Verify a draft from the original release tag. No signing key is needed.
set -euo pipefail
cd "$(dirname "$0")/.."
die() { print -u2 -- "$1"; exit 1; }
repo=ximatai/MixGlide
[[ "${GITHUB_REPOSITORY:-}" == "$repo" && "${GITHUB_REF:-}" == "refs/tags/$RELEASE_TAG" &&
   ( "${GITHUB_EVENT_NAME:-}" == push || "${GITHUB_EVENT_NAME:-}" == workflow_dispatch ) ]] || die "Use the release tag"
[[ "${SIGNING_TEAM:-}" =~ '^[A-Z0-9]{10}$' ]] || die "Set the MIXGLIDE_TEAM_ID repository variable"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
tag="v$version"
[[ "${RELEASE_TAG:-}" == "$tag" && "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "Tag must be $tag"
[[ "${PUBLISH:-}" == true || "${PUBLISH:-}" == false ]] || die "Select verify or publish"
sha="$(git rev-parse HEAD)"
[[ "$sha" == "$GITHUB_SHA" ]] || die "Checkout does not match the workflow commit"
base="repos/$repo"
image="MixGlide-$version-arm64.dmg"
verify_commit() {
  [[ "$(gh api "$base/commits/main" --jq .sha)" == "$sha" ]] || die "main has moved"
  [[ "$(gh api "$base/commits/refs%2Ftags%2F$tag" --jq .sha)" == "$sha" ]] || die "Tag does not match main"
  [[ "$(gh api "$base/actions/workflows/ci.yml/runs?head_sha=$sha&event=push&branch=main" --jq '.workflow_runs[0].conclusion')" == success ]] ||
    die "The most recent push CI for this commit has not passed"
}
draft() {
  gh release view "$tag" --repo "$repo" --json databaseId,tagName,isDraft,isPrerelease,targetCommitish,name,body,assets |
    jq -ceS --arg tag "$tag" --arg image "$image" '
      select(.isDraft and .tagName == $tag and (.isPrerelease | type == "boolean"))
      | select((.assets | map(.name) | sort) == ([$image, "SHA256SUMS", "appcast.xml"] | sort))
      | select(all(.assets[]; .state == "uploaded" and (.digest | startswith("sha256:"))))
      | {id: .databaseId, isPrerelease, targetCommitish, name, body,
         assets: [.assets[] | {name, digest}] | sort_by(.name)}'
}
verify_commit
before="$(draft)" || die "Expected the DMG, SHA256SUMS and appcast.xml in the draft"
if [[ "${EXPECT_STABLE:-}" == 1 ]]; then
  jq -e --arg sha "$sha" '.isPrerelease == false and .targetCommitish == $sha' <<< "$before" >/dev/null ||
    die "Expected the stable draft for the tagged commit"
fi
dir="$(mktemp -d "${RUNNER_TEMP:-/tmp}/mixglide-release.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
gh release download "$tag" --repo "$repo" --dir "$dir" --pattern "$image" --pattern SHA256SUMS --pattern appcast.xml
for file in "$image" SHA256SUMS appcast.xml; do
  digest="$(shasum -a 256 "$dir/$file" | awk '{print $1}')"
  jq -e --arg name "$file" --arg digest "sha256:$digest" 'any(.assets[]; .name == $name and .digest == $digest)' <<< "$before" >/dev/null ||
    die "Downloaded file differs from draft: $file"
done
curl --proto '=https' -fsS --retry 3 -H 'Cache-Control: no-cache' \
  "$(plutil -extract SUFeedURL raw scripts/updates.plist)" -o "$dir/previous.xml"
swift scripts/verify-appcast.swift "$dir" "$dir/previous.xml"
./scripts/verify-dmg.sh "$dir/$image" "$SIGNING_TEAM"
verify_commit
[[ "$(draft)" == "$before" ]] || die "The draft changed during verification"
if [[ "$PUBLISH" == true ]]; then
  id="$(jq -r .id <<< "$before")"
  preview="$(jq -r .isPrerelease <<< "$before")"
  gh api --method PATCH "$base/releases/$id" -F draft=false -F "prerelease=$preview" --jq .html_url
else
  print "Verified $tag. The release remains a draft."
fi
