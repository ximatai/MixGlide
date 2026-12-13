#!/bin/zsh
# Run only after production approval, in an ephemeral hosted macOS VM.
set -euo pipefail
umask 077
cd "${0:a:h:h}"
[[ "$GITHUB_REPOSITORY" == ximatai/MixGlide && "$GITHUB_REF" == refs/heads/main &&
   "$GITHUB_EVENT_NAME" == workflow_dispatch && "$RUNNER_ENVIRONMENT" == github-hosted &&
   "$GITHUB_SHA" == "$(git rev-parse HEAD)" && "$RUNNER_OS" == macOS ]] || exit 1
: "${P12_BASE64:?}" "${P12_PASSWORD:?}" "${API_KEY_BASE64:?}" "${API_KEY_ID:?}" "${API_ISSUER:?}"
typeset +x P12_BASE64 P12_PASSWORD API_KEY_BASE64 API_KEY_ID API_ISSUER
work="$(mktemp -d "$RUNNER_TEMP/mixglide.XXXXXX")"
chain="$work/sign.keychain-db"
trap 'security delete-keychain "$chain" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT
password="$(openssl rand -hex 32)"
security create-keychain -p "$password" "$chain"
security set-keychain-settings -lut 10800 "$chain"
security unlock-keychain -p "$password" "$chain"
security list-keychains -d user -s "$chain"
print -rn -- "$P12_BASE64" | base64 -D > "$work/developer.p12"
security import "$work/developer.p12" -k "$chain" -P "$P12_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$chain" >/dev/null
print -rn -- "$API_KEY_BASE64" | base64 -D > "$work/AuthKey.p8"
xcrun notarytool store-credentials mixglide-ci --keychain "$chain" --key "$work/AuthKey.p8" \
  --key-id "$API_KEY_ID" --issuer "$API_ISSUER" --validate
unset P12_BASE64 P12_PASSWORD API_KEY_BASE64 API_KEY_ID API_ISSUER password
./scripts/package-release.sh --cloud "$SIGNING_TEAM" "$chain"
