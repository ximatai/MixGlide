# Contributing to MixGlide

MixGlide targets Apple Silicon and macOS 26 or later. Use Xcode 27.1 or later and its command line tools. The application target uses [Sparkle](https://sparkle-project.org/). Keep its Xcode package reference, Package.resolved and [license](Resources/Sparkle-LICENSE.txt) in sync. The first build needs network access to resolve that package.

## Test a change

Run the checks relevant to your change from the project root. CI runs the full set. For documentation changes, check links and examples.

```sh
./Tests/run-offline-checks.sh
./scripts/check-archive.sh --test-dmg
./Tests/run-release-checks.sh
./Tests/run-cloud-checks.sh
```

The [CI checks](.github/workflows/ci.yml) exercise the controller with simulated hardware and DSP buffers, compile and inspect a Release archive, mount a temporary test DMG read-only, verify a signed Sparkle feed with a disposable test key and test notarization and draft publication with simulated services. No real audio is played. Never distribute a local test image.

For local UI work, `./scripts/build-beta.sh --live-readonly` produces an isolated beta and runs additional checks against the Mac's audio inventory. It builds two optional tone players without starting playback. Keep a low physical listening level during manual checks. Do not infer audible isolation from an activity icon or a simulated test.

- Use [the architecture notes](docs/ARCHITECTURE.md) to locate the control, device and realtime code. Keep blocking work, memory allocation and ownership queries out of realtime callbacks.
- Keep English and Simplified Chinese text in the catalogs under `Resources/`. The archive check verifies keys, placeholders and compiled translations.
- To reproduce the README previews, run `./Tools/DesignPreview/render.sh --readme`. Inspect `build/design-compact/readme/` before copying the four PNGs into `docs/images/`. The fixture uses simulated data and installed system icons. Never commit private review screenshots, local logs or signing material.
- If a change affects audio behavior, include a focused regression test. In a pull request, describe the user-visible result, tests performed and any hardware checks still outstanding.

## Report an issue

Include your macOS and MixGlide versions, the affected app, the output type, reproduction steps, and what you heard. Redact personal information and avoid posting raw inventories. **Settings → General → Copy Diagnostics** provides a short summary without app or device names. Report a sudden volume increase or audio leakage without trying to reproduce it at high volume.

[Cloud release](docs/CLOUD-RELEASE.md#release) · [双音源验收](docs/五分钟真机验收.md) · [Privacy](docs/PRIVACY.md) · [GPL-3.0-only](LICENSE)
