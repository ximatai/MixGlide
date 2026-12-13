# Cloud distribution

Use the protected GitHub environments for stable releases. Starting a run from a new computer requires GitHub access only. The hosted Mac builds, signs and notarizes the release.

## Release

1. Check Actions access in `ximatai/MixGlide` and look for an existing release first.
   For an existing draft, verify its tag matches the current main SHA, inspect the three attachments and skip to the draft path in step 4. For a public release, check rollout status in step 5.
   Review the [checks for this change](RELEASE.md#before-tagging). Merge the version in
   `Info.plist`, a build number higher than every published build (including previews)
   and bilingual `docs/RELEASE-X.Y.Z.md` through a PR. Wait for main CI on that commit.
   Keep main at that SHA through rollout.
2. Run [Build and distribute MixGlide](../.github/workflows/distribute.yml) on `main` with the exact tag, e.g. `v0.4.1`. Use `draft` for installation testing or `publish` for an authorized direct rollout. Both create a real tag. For a rehearsal use [verify](#verify-the-setup-without-publishing).
3. Review the SHA, tag, workflow changes and mode before approving `production`. The hosted Mac checks the archive, signs and notarizes the app and DMG, signs the feed and verifies the draft.
4. With `publish`, the feed workflow starts automatically. With `draft`, test the signed installer, run [Verify GitHub Release](../.github/workflows/release.yml) on `main` with the same tag and Publish enabled, approve `production` again, then continue to step 5.
5. Check the public release and the feed run for this tag. If rollout has not started, run [Publish signed update feed](../.github/workflows/updates.yml) on `main` with the same tag and `first_feed=false`. Use the existing run if one is in progress. Approve `github-pages` when prompted.
6. Verify Latest, the DMG, SHA256SUMS and signed appcast.xml. Compare the live feed with the signed XML. Update both README download links through a PR if needed.

Never overwrite published assets or move a conflicting tag. If only Pages failed, retry only the feed. For an expired archive before draft creation, rerun all build jobs.

## One-time setup

For solo maintenance, require a pull request and a passing Apple Silicon check on
main, with zero required peer approvals. Administrators retain an
emergency path. Review all changes to build inputs, scripts, workflows and owners
before approving production. Repository administrators can change these settings.

Limit both GitHub environments to the main branch. Require the designated maintainer as reviewer for each, permit
self-review and disable environment bypass. Keep github-pages free of signing secrets.
The Pages approval controls when the published build reaches installed clients.
Use the existing repository variable MIXGLIDE_TEAM_ID.

After review, a signing administrator must provision these **production environment**
secrets in GitHub Settings. Keep encrypted offline backups, including the original
Sparkle key. Never attach private material to issues, artifacts, logs or chat.

| Name | Value |
| --- | --- |
| DEVELOPER_ID_P12_BASE64 | Base64 of a password-protected Developer ID Application PKCS#12 with its private key |
| DEVELOPER_ID_PASSWORD | PKCS#12 import password |
| NOTARY_KEY_BASE64 | Base64 of a dedicated App Store Connect team API key file for notarization |
| NOTARY_KEY_ID | Apple key ID |
| NOTARY_ISSUER_ID | Team API issuer UUID |
| SPARKLE_PRIVATE_KEY | Existing Sparkle signing key in Sparkle's exported text format, with no second encoding |

When upgrading Sparkle, review the generator and update its digest in `scripts/check-sparkle-tool.sh` alongside the dependency lockfile.

Use dedicated credentials where possible. The Sparkle public key must still match
scripts/updates.plist. If a key is missing, stop and restore the backup. Never replace
it just to make a release pass. Treat every production approval as authorization for
the selected workflow revision to use the signing material.

## Verify the setup without publishing

Run **Build and distribute MixGlide** from main with the version in Info.plist
(prefixed with `v`) and the default **verify** mode. Check the SHA and approve production.
This signs and submits the app and DMG to Apple for real notarization, validates both
tickets and tests Sparkle signing. It creates no tag, release or Pages deployment.
The signed files stay on the temporary runner.

## Offline rehearsal

See [local checks](../CONTRIBUTING.md#test-a-change) for the CI commands. They use simulated services and disposable keys. Use `verify` to exercise real signing and notarization.
