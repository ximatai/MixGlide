# Releasing MixGlide on GitHub

MixGlide is distributed as one free, GPL-3.0-only application. The app ID is `com.aruistar.mixglide`. Keep the sandbox, Hardened Runtime, privacy manifest and system audio usage text. The GitHub organization name does not change the application ID or preferences.

Start with [cloud distribution](CLOUD-RELEASE.md#release). Use the manual instructions below only for local signing. Forks need their own signing identity, feed and download URLs.

## Before tagging

Review the changes since the last release, including any new assets, licensing, privacy disclosures and build inputs. Check the version, notes and [CI](../.github/workflows/ci.yml) on the exact main commit. Reuse relevant test results for unchanged code. Docs-only edits need a link and accuracy check, with no app release.

For an app change, launch the candidate, open the mixer, try the changed behavior and quit normally. Add the applicable checks below. Record what passed and any untested risk in the PR. Pause for a known regression or an unverified critical path. Never infer audible isolation from CI or meter activity.

| Change | Additional checks |
| --- | --- |
| Panel, menus or shortcuts | Try the affected entry points, first click, keyboard focus and Esc. Check VoiceOver for changed controls. For window recall, use `./Tests/run-panel-recall.sh` with existing event access and `./Tools/DesignPreview/render.sh --first-click`. |
| Audio processing, routing or lifecycle | Run the [two-source listening check](五分钟真机验收.md). Check affected outputs for leakage, unexpected gain and recovery on exit. Exercise browsers for attribution changes, reconnect for device changes and sleep/wake for session changes. |
| Permissions, first launch or stored settings | Test the affected consent, denial or upgrade path. Use a clean account for first-run behavior and confirm existing preferences survive migration. |
| Packaging, signing, entitlements or updater | Use a locally signed candidate. Check installation in a separate account before publishing. For updater changes, [test the upgrade](#test-an-upgrade) from a previous signed build once the feed is live. |

For changes to OS compatibility or core audio routing, cover both the minimum and current macOS versions. Stop testing if sound unexpectedly gets louder or leaks to another output.

## Manual signing only

Keep the original Sparkle key in the signing Mac’s login Keychain under `com.aruistar.mixglide` and retain an encrypted backup. Check it against [updates.plist](../scripts/updates.plist). Replacing the key breaks updates for existing users. Keep private material out of source control and PR workflows.

Configure a [Developer ID Application identity](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) on the signing Mac. Keep the private key in the local keychain. For [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), use a local `asc` profile with certificate read access and Notary API access, or a `notarytool` keychain profile. Set the **non-secret** GitHub Actions repository variable `MIXGLIDE_TEAM_ID` to the ten-character signing team ID. Never put passwords, private keys or signing archives in source control or pull request workflows.

### Build on the signing Mac

Start from a clean checkout of the approved main commit. Set `TEAM_ID` to the team identifier. Keep the tag local for testing. Pushing it starts a separate production build and automatic public rollout. Optionally set `UPDATE_NOTES` to an absolute path to a reviewed bilingual UTF-8 plain text summary to embed in the signed update. The following commands use the active `asc` profile. The signing Mac for the first preview used `asc` 7.13.0.

```sh
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
git tag -a "v$version" -m "MixGlide $version"
./scripts/package-release.sh --notarize-asc "$TEAM_ID"
```

The `asc` route matches the local signing certificate against the selected team before each upload. It checks Apple's acceptance log against the exact file digest before stapling. Each local JSON receipt records the submission ID and pre-stapling digest. To inspect an interrupted request, use `asc notarization status --id "$ID"` or `asc notarization log --id "$ID" --fetch`. Running `scripts/notarize-asc.py` with the same identity fingerprint, unchanged artifact path and receipt resumes verification without uploading again.

To use Apple's command-line tool instead, set `NOTARY_PROFILE` to the name of an existing keychain profile and run this packaging command in place of the one above.

```sh
./scripts/package-release.sh --notarize "$TEAM_ID" "$NOTARY_PROFILE"
```

Both modes build from a fresh export of the tagged commit, rerun the offline tests and archive Release. The script signs the app with a secure timestamp, requests Apple notarization, staples the ticket, creates a DMG with the license and Applications shortcut, signs and notarizes the image, then verifies the mounted app and checksum. After verification, the pinned `generate_appcast` tool signs the final DMG bytes and embeds a signature in `appcast.xml`. Review the first Keychain access prompt on the signing Mac. The package script checks both signatures against the pinned public key. Editing the feed or replacing the DMG invalidates the signatures. The app and image are sent to Apple. Nothing is published to GitHub by this command. For a failed `notarytool` submission, inspect the submission ID in the package directory and use `xcrun notarytool log` with the same profile.

### Verify the local package

Run `swift scripts/verify-appcast.swift "$PACKAGE_DIR"` and `./scripts/verify-dmg.sh "$PACKAGE_DIR/MixGlide-$version-arm64.dmg" "$TEAM_ID"`. Use [cloud distribution](CLOUD-RELEASE.md#release) for publication. Do not upload a competing draft.

## Test an upgrade

On a test Mac, install a previous signed updater-enabled build under Applications. Check that an opted-out launch makes no update request. Try manual checking, opting in, a scheduled reminder without focus changes, postponing a restart while processing audio, and completing installation while idle. Verify the new build number, favorites, volume preferences, permission state and a single running instance. Verify the GitHub Releases link when offline checks fail. For a bad release, ship a corrected build with a higher number.
