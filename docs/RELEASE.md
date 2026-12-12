# Releasing MixGlide on GitHub

MixGlide is distributed as one free, GPL-3.0-only application. The app ID is `com.aruistar.mixglide`. Keep the sandbox, Hardened Runtime, privacy manifest and system audio usage text. The GitHub organization name does not change the application ID or preferences.

## Routine CI

[MixGlide CI](../.github/workflows/ci.yml) runs on pushes to main, version tags, pull requests and manual dispatches. The [Xcode 27 runner](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) supports the layered icon. Xcode 26 failed to compile this asset. The app still targets macOS 26. CI has read-only repository access and uses no signing credentials. See [local checks](../CONTRIBUTING.md).

## Before tagging

1. Complete [browser and hardware checks](BETA-0.3.0.md) on the minimum and current OS. Verify authorization, independent playback, reconnect, mute, sleep, VoiceOver and exit behavior. Check for unexpected permission requests and original sound returning at a higher level.
2. Review the exact source, asset rights, commit metadata, release notes, [privacy statement](PRIVACY.md) and [license](../LICENSE). Make the corresponding source available to recipients alongside the binaries. Do not include private captures or local diagnostics.
3. Update the version and build number in `Info.plist`, both READMEs and release notes. Merge the reviewed changes into main. Verify [CI](https://github.com/ximatai/MixGlide/actions/workflows/ci.yml) is green on that exact commit.
4. Configure a [Developer ID Application identity](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) and an [Apple notarization profile](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) on the signing Mac. Keep the private key and profile in the local keychain. Set the **non-secret** GitHub Actions repository variable `MIXGLIDE_TEAM_ID` to the ten-character signing team ID. Never put passwords, private keys or signing archives in source control or pull request workflows.

## Build on the signing Mac

Start from a clean checkout of the approved main commit. Set `TEAM_ID` and `NOTARY_PROFILE` in the shell to the team identifier and the name of the existing keychain profile. Create the version tag once, after final approval of the source.

```sh
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
git tag -a "v$version" -m "MixGlide $version"
./scripts/package-release.sh --notarize "$TEAM_ID" "$NOTARY_PROFILE"
```

The script builds from a fresh export of the tagged commit, reruns the offline tests and archives Release. It signs the app with a secure timestamp, requests Apple notarization, staples the ticket, creates a DMG with the license and Applications shortcut, signs and notarizes the image, then verifies the mounted app and checksum. The app and image are sent to Apple. Nothing is published to GitHub by this command. If notarization fails, inspect the submission ID in the package directory and use `xcrun notarytool log` with the same profile.

## Verify and publish

Install from the verified image on a separate test account before distributing. Set `PACKAGE_DIR` to the package directory printed above and `NOTES` to the reviewed release notes file. Use only the DMG and its SHA256SUMS. Leave the archive, intermediate ZIP and notarization responses on the signing Mac.

```sh
git push origin "refs/tags/v$version"
gh release create "v$version" --verify-tag --draft --title "MixGlide $version" \
  --notes-file "$NOTES" "$PACKAGE_DIR/MixGlide-$version-arm64.dmg" "$PACKAGE_DIR/SHA256SUMS"
```

Wait for tag CI. In **Actions → Verify GitHub Release → Run workflow**, select main, enter the tag and leave **Publish the verified draft** off. The [verifier](../scripts/verify-release.sh) checks the exact Git commit, latest push CI, tag, draft assets, hashes, expected team, notarization tickets, Gatekeeper and app contents. It checks the draft again after validation. Published versions should retain the tag so that the matching source is available.

Only after explicit publication approval, rerun that workflow with **Publish the verified draft** on. It repeats verification before publishing. Confirm the public release page, source links, DMG download and checksum. Update any remaining pre-release notices in both READMEs. There is no automatic upload from a pull request or beta build.
