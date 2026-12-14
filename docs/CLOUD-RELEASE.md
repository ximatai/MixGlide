# Cloud distribution

## Release

Pushing one protected version tag authorizes the entire stable rollout, including Apple signing and notarization, GitHub Latest and Sparkle. No second approval is required. A new computer needs Git and authorized GitHub access only.

1. Check existing tags, releases and Actions runs in `ximatai/MixGlide`. For an existing tag, see [recovery](#recovery). For a test build, use the [local checks](../CONTRIBUTING.md#test-a-change) without pushing a tag.
2. Complete the [checks for this change](RELEASE.md#before-tagging). Merge the new version, a build higher than all previous builds and bilingual `docs/RELEASE-X.Y.Z.md` via PR. Review the signing inputs and workflows. Confirm [protections](#one-time-setup) and successful main push CI for the exact commit. Keep main at this commit through rollout.
3. Only after authorization to go live, push one tag matching Info.plist. Substitute the reviewed SHA and version below.

```sh
git fetch origin main --tags
test "$(git rev-parse origin/main)" = "$REVIEWED_SHA" &&
  git tag -a "v$VERSION" "$REVIEWED_SHA" -m "MixGlide $VERSION" &&
  git push origin "refs/tags/v$VERSION"
```

4. Follow [Build and distribute MixGlide](../.github/workflows/distribute.yml) through draft verification, publication and Pages. Verify Latest, download the three assets, verify the DMG and signed appcast, and compare the live XML byte for byte. Update both README links via PR.

## Recovery

- Before a draft exists, check Apple submission history if the submission outcome is unclear. Rerun failed jobs for transient errors, or the whole run if its archive expired.
- For a complete draft, retry the publication job. If the original run cannot resume, run `gh workflow run release.yml --ref "v$VERSION"` to verify and publish it, then start the feed separately. Stop and inspect incomplete or conflicting drafts.
- For a public release, retry the failed feed job or run `gh workflow run updates.yml --ref "v$VERSION"` if no rollout is active. An identical signed feed is safe to redeploy. A changed feed requires a higher version and build.
- Never move a release tag or replace published assets. For a source correction, use a new version and build.

## One-time setup

Require a PR and passing Apple Silicon CI on main. Solo maintenance uses zero peer approvals and an administrator emergency path. Use two active tag rulesets on `v*`. Restrict creation to the designated release team, and prohibit updates and deletions without bypass. Check team membership before tagging. Administrators can change these settings.

Allow only tags matching `v*.*.*` in both `production` and `github-pages`, with no branch access or required reviewers. Keep signing secrets out of Pages. Use the repository variable MIXGLIDE_TEAM_ID.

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

Keep the original Sparkle key matching scripts/updates.plist. Restore missing credentials from backup. Never rotate the key just to make a release pass.
