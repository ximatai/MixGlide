# Cloud distribution

This workflow starts with the release **after** 0.4.0 (57). The existing signed feed
is the baseline. Local Developer ID packaging remains available in [RELEASE.md](RELEASE.md).

## One-time setup

For solo maintenance, require a pull request and a passing Apple Silicon check on
main, with zero required peer approvals. Administrators retain an
emergency path. Review all changes to build inputs, scripts, workflows and owners
before approving production. Repository administrators can change these settings.

Limit both GitHub environments to the main branch. Require aruis for each, permit
self-review and disable environment bypass. Keep github-pages free of signing secrets.
The second approval controls when the published build reaches installed clients.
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

Use dedicated credentials where possible. The Sparkle public key must still match
scripts/updates.plist. If a key is missing, stop and restore the backup. Never replace
it just to make a release pass. Treat every production approval as authorization for
the selected workflow revision to use the signing material.

## Verify the setup without publishing

Run **Build and distribute MixGlide** from main with the version in Info.plist
(e.g. v0.4.0) and the default **verify** mode. Check the SHA and approve production.
This signs and submits the app and DMG to Apple for real notarization, validates both
tickets and tests Sparkle signing. It creates no tag, release or Pages deployment.
The signed files stay on the temporary runner.

## Release

1. Merge the new version, higher numeric build number and bilingual
   docs/RELEASE-X.Y.Z.md through a PR. Complete the [hardware checks](RELEASE.md#before-tagging)
   and wait for main CI at the release commit. Avoid merging other changes until rollout finishes.
2. Run **Build and distribute MixGlide** on main with the exact tag, for example
   v0.4.1. Select **draft** for a staged release. This creates a real tag and
   signed draft, not a simulation. The archive job runs without environment credentials.
3. Inspect the SHA, tag, workflow changes and mode. Approve production.
   A fresh hosted Mac checks the archive digest, signs, notarizes, staples, validates
   the mounted app and signs the feed. It rejects a non-increasing build or an
   unreachable previous feed. A missing tag is created on the approved SHA.
   Tags created by GITHUB_TOKEN do not trigger another push CI, so the workflow
   checks the original main push explicitly.
4. For a draft, test installation separately, then run **Verify GitHub Release**
   on main with the same tag and Publish enabled. Approve production. Follow with
   **Publish signed update feed** for that tag, first_feed off. If **publish** was
   selected in step 2, the workflow publishes after verification and calls the feed
   workflow automatically. Approve github-pages after checking the public release.
5. Verify Latest, download and validate all three public assets, compare the live
   appcast with the signed XML and update both README links through a PR.

If a draft exists, inspect its three attachments and resume verification instead
of recreating it. Never overwrite a published asset. If publication succeeded but
Pages failed, retry only the update feed workflow. A retry uses the archive name
and digest reported by the build job. After its one-day retention, rerun all jobs.
When upgrading Sparkle, review the new generator and update its digest in
`scripts/check-sparkle-tool.sh` together with the dependency lockfile.

## Offline rehearsal

Run `./Tests/run-cloud-checks.sh`, `./Tests/run-release-checks.sh` and
`./scripts/check-archive.sh --test-dmg`. These use simulated publishing,
temporary signing fixtures and a local disk image. They cannot establish Apple
account access, production Keychain import or the final approval decisions.
