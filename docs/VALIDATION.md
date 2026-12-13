# Historical validation results

These results apply to the builds named below. Use the [release checklist](RELEASE.md#before-tagging) for current changes.

The user confirmed that Tone A switched from DELL U2520DR to the Mac mini speakers on [0.2.0 Build 20](阶段复核.md). The user also confirmed that per-device volume memory and device disconnection and reconnection worked as expected. Sleep/wake recovery still needs hardware validation.

## 0.3.0 · Public preview

The [published preview](https://github.com/ximatai/MixGlide/releases/tag/v0.3.0) uses Build 56 from [commit 4bce203](https://github.com/ximatai/MixGlide/commit/4bce203e262dfadbd88d59f6da354f1fe3e2c987). All 117 tracked files matched the export used for the Release archive. The signing Mac used a local Developer ID Application identity and the Apple Notary API through `asc`. Both the app and the disk image received an Accepted result with zero reported issues. Each log digest matched the file before stapling.

The [tag build](https://github.com/ximatai/MixGlide/actions/runs/48975330854), [draft verification](https://github.com/ximatai/MixGlide/actions/runs/48975699188) and [publication run](https://github.com/ximatai/MixGlide/actions/runs/48975789922) passed. An anonymous download of both assets matched the local copies byte for byte. Gatekeeper accepted the downloaded image and the app on its read-only mount. The final DMG SHA-256 is `3c1ae7493ef3073c4da7b7bcfa047878320b443abf3f10edf460c74bbad9b62a`.

The app on the image was inspected without launching it. First installation, real display playback, other Mac models and the minimum OS remain to be tested. The local review build has separate diagnostic commands.

## GitHub Actions and local packaging

The [first complete packaging run](https://github.com/ximatai/MixGlide/actions/runs/48971673282) built commit `4a9226b` on Apple Silicon with Xcode 27.1. It passed the offline regressions, Release archive, 285 localization keys, test disk image readback and simulated publication checks. The initial macOS 26 runner failed in actool on the Xcode 27 icon. A second run exposed a timing assumption in the simulated output tests. Those assertions now wait for the actual state transition with a bounded deadline.

A local test image mounted read-only with the verified app, GPL license and Applications shortcut. A checksum mismatch and an ad hoc signature presented for Developer ID verification both failed as expected. Mock publication checks covered verification-only mode, explicit publication, failed CI, a non-draft, modified downloads, invalid signing, extra files, changed draft identity and a moved branch.

## Build 56 · Software volume verification

`./Tests/run-route-dsp.sh` exercises a simulated browser at 67%, an idle client, a protected bridge, a second player and an unknown output. A silent master tap closes after 450 ms when only individually routed audio is observed. An uncertain source retains the three-second window. Tests cover a real signal in the simulated master, stale cancellation, changed output and failed release without a panel timer. `Tools/DesignPreview/render.sh --volume` renders seven header states in both languages. Actual playback and switching the master on a fixed-level display still require a listening test.

## Build 55 · WebKit host discovery in the sandbox

On December 12, 2026, a read-only comparison on macOS 27.2.1 found a Safari client and five shared WebKit GPU clients. The optional responsibility query associated one with Safari in both sandboxed and unsandboxed probes. During existing playback, the sandboxed Build 54 inventory reported an idle Safari client and an active unresolved WebKit GPU client. Build 55 reported the same two Core Audio objects together under active Safari. The other four WebKit helpers remained outside Safari. This verifies attribution on that Mac. It does not verify audible gain, simultaneous playback or future OS compatibility.

Offline tests cover invalid and changed PIDs, missing or mismatched host metadata, WebKit cache invalidation and 3,000 simulated inventory changes. The beta passed the localization checks and five read-only panel cycles. A separate Release archive passed the bundle audit, including the absence of a hard link dependency on the optional lookup. No playback was started and no volume or output writes were requested by the checks.

## Build 54 · Web audio attribution

On December 12, 2026, sandboxed and unsandboxed read-only probes found five shared WebKit GPU clients in Core Audio. For the same PIDs, NSRunningApplication returned a shared location for four and no URL for one. SecCodeCopyPath returned shared code for all five. Neither probe established a host. The sandboxed inventory grouped a direct Safari client and a Chrome helper under their respective apps. Edge was idle and only its installed bundle structure was checked.

Only a synthetic embedded XPC fixture passed the new host check. Shared helpers, unrelated paths and mismatched identifiers stayed unresolved. Verify actual playback with Safari, Chrome and Edge individually and with a second WebKit app before claiming browser coverage. Check that changing one app never affects the other.

The beta passed 285 localization keys, 3,000 inventory transitions and five read-only HAL cycles with the default device unchanged. The local Release archive passed its bundle audit. After replacing Build 53, the live panel showed the idle state. Web-only and mixed states were checked with simulated inputs across both layouts and both languages. No test audio was started.

## Build 53 · Audio process transfers

The initial manual [MixGlide CI](XCODE-CLOUD.md) build of `5aae7a8` completed on Xcode 27.2 and macOS 27.2.1. GitHub received a successful macOS check. This baseline predates the post-build script. A separate local Release archive signed with Apple Development passed the bundle audit with the expected team, sandbox and Hardened Runtime enabled, and debugging disabled. No distribution was performed.

On December 12, 2026, a simulated backend reported one Core Audio object under four successive conditions. An isolated probe counted open application taps after each step. The same probe ran against Build 52 and against the updated controller and tap implementation.

| Condition | Build 52 | Build 53 |
| --- | ---: | ---: |
| App A is muted | 1 | 1 |
| The owner is temporarily unknown | 1 | 1 |
| The same object now belongs to B, with no saved adjustments | 1 | 0 |
| B receives a volume adjustment | 2 | 1 |

Both versions released all mock taps at shutdown. The regression in `Tests/ControllerChecks.swift` covers partial transfers, unresolved siblings, reversed display order, failed process updates, simultaneous playback on the receiver, and a failed close. Run `./Tests/run-route-dsp.sh` to repeat it without playing audio.

The original local stress probe exercised 3,000 inventory changes across 12 simulated objects. The same scenario now runs in the [offline suite](../Tests/run-offline-checks.sh) with a fixed seed and stable owner order. It checks for overlapping application taps at each successful open, update and close, including intermediate states. Shutdown must release every process.

The beta passed the offline suite including 281 localization keys. Two read-only HAL inventories on macOS 27.2.1 found no duplicate process membership. Five offscreen panel cycles left the default output unchanged at the checkpoints. The local Release archive passed its bundle checks. Xcode Analyze returned zero AudioDSP diagnostics. Xcode again logged a missing OS version for the Any Mac placeholder. The archive reports a macOS 26.0 deployment target.

After in-place replacement the sole running copy matched the verified beta. The recovery copy matched Build 52. The live panel, menu bar template and settings were inspected. General displayed 0.2.1 (53), Apps retained the configured independent output, and Escape closed Settings. Processing stayed paused.

The ownership change is reproduced with injected data. The tests do not demonstrate that a particular browser transfers objects in this way or that an unidentified WebKit process belongs to Safari. Browser playback, microphone bridge continuity, device unplugging and wake behavior still need listening tests.

## Build 52 · Layered app icon

December 12, 2026. Icon Composer 27.2 opened and saved the five SVG layers in [AppIcon.icon](../Resources/AppIcon.icon). The [preview script](../Tools/DesignPreview/render-icon.sh) exported Default, Dark, Clear Light, Clear Dark, Tinted Light and Tinted Dark for design generations 26 and 27. Independent lighting left fine seams in the early renders. Combined lighting within each foreground group resolved them without flattening the vectors.

The local beta and Release archive passed the signature and bundle checks. Both compiled catalogs contained three appearance stacks with five vectors and four lit layers in each. The fallback ICNS files were identical. The 16, 32, 128 and 256 pixel renditions were inspected at native size. The local archive log included an Xcode destination metadata message for the Any Mac placeholder. Archiving succeeded.

The offline suite and five read-only discovery cycles passed. After the in-place upgrade on macOS 27.2.1, the running onboarding panel and General settings showed the new icon. General displayed 0.2.0 (52). The original single-color menu bar template remained in place. The running package matched the verified beta and the recovery copy matched Build 51. Processing stayed paused. The macOS 26 check used the renderer only. No live playback or permission changes were part of this icon check.

## Build 51 · MixGlide

On December 12, 2026, local checks ran on Apple Silicon with macOS 27.2.1 and Xcode 27.2. The declared minimum is macOS 26.0. Testing on 26 is still required.

- Run `./scripts/build-beta.sh --live-readonly` for an isolated source snapshot, signed package, round-trip ZIP verification, audio simulations and read-only hardware discovery. It builds the two optional sound sources without starting them. The sandboxed executable reported five outputs. The separate offscreen harness observed five panel lifecycles with no output change at its checkpoints. Its backend disables processing and metering.
- `./scripts/check-archive.sh` produces a local Release archive without the beta compilation condition. The bundle checks cover the app identifier, native icon resources, sandbox entitlements, privacy manifest, localizations and known legacy process symbols. The local ad-hoc signature cannot establish App Store eligibility. Xcode emitted a diagnostic about missing OS-version metadata for the Any Mac placeholder. It archived the arm64 executable successfully. The Release build and archive logs showed no compiler warnings. Xcode Analyze completed, and its AudioDSP report contained zero diagnostics.
- The route tests cover explicit pause, first-run consent, nine preference groups, refusal to overwrite existing values, current and legacy mixer exclusion, unresolved WebKit clients, held sessions, failed starts and pending monitor teardown over 500 cycles. The two-stream DSP checks cover 44.1, 48 and 96 kHz. The package localization suite exercises 280 keys, English and Simplified Chinese, fallback, French percentage spacing and pseudo-localized strings.
- `./Tools/DesignPreview/render.sh --experience` exercises menu contents and row hover isolation. `./Tools/DesignPreview/render.sh --settings` renders both localized privacy sheets and settings. Both welcome images include the compiled blue icon. Some native controls, including the header menu, use separate layers. Confirm them in a running window. The seven first-click cases in `./Tools/DesignPreview/render.sh --first-click` exercised both layouts, independent device labels, the header and output selection.
- For this local upgrade, use `MIXGLIDE_REVIEW_SETTINGS=1 swift scripts/replace-running.swift build/<candidate>`. The installer asks the single previous instance to terminate, verifies imported keys in another process and preserves the previous bundle. It checks only the project's own running copy. Personal screenshots and preferences do not belong in the repository.

The Build 50 to Build 51 upgrade read back five preference keys, including all three stored app routes. One explicit output remained visible in the Apps settings pane. Positive processing consent was left behind. The real menu bar item, onboarding panel, settings, version, icon and privacy sheet were inspected. The local process was paused. The optional sound sources were never launched. System authorization and hardware controls were left to the user.

In the final build the settings form uses the window's Escape handling, including after a sheet returns focus. The live window check opened an empty scene draft and used Escape to return to the library without saving. Command-W then closed only the scene library. The first Escape in Privacy Policy returned to General. The next Escape closed Settings. AppKit recorded both window closes, and the menu bar process remained running. The offscreen window regression in `Tests/LiveReadOnly.swift` also checks key repeats and extra modifiers.

Outstanding checks include real playback and host attribution, especially Safari and shared WebKit services, system recording consent and denial, the menu bar indicator with real sessions, aggregate taps, hot-plug, sleep and wake, keyboard and VoiceOver navigation, login items and distribution signing. See the [release checklist](RELEASE.md).

## Build 49 · Settings and offline configuration

Run `./Tools/DesignPreview/render.sh --settings` to inspect appearance, general, saved apps and the empty list in English and Simplified Chinese. The fixtures use synthetic apps and inactive login/shortcut backends. `checkManagedApps` uses an isolated defaults suite and an empty process inventory to check overlapping records, duplicate names, missing names, stale output confirmations, selective removal and persistence.

For this historical Build 49 window inspection, the replacement command used `APPMIXER_REVIEW_SETTINGS=1`. The development launch first captures its own panel, then opens and captures its own settings window. Check for new Panel and Settings PNG files in the running directory. Neither screenshot proves a menu click. Exercise the application list and open the scene library without applying changes. Close a blank creation form and check that reopening shows the library.

On Build 49 the live settings window showed the stored output for an offline app. The accessibility tree exposed names for both the shortcut and level toggles. Opening the scene library, entering a blank draft, pressing Escape, closing from the library and reopening returned to the library. The sharing overlay obscured the native close control in the draft. Direct draft closure remains a manual check. No saved scene or actual audio preference was changed.

## Build 45 · Session teardown

The route tests use two simulated monitors per cycle. All 1,000 instances were released over 500 open/close cycles. When both closes failed, neither monitor was replaced or lost. Shutdown retried both successfully after the injected fault cleared. Actual HAL teardown failures remain untested.

The performance command below also opens and closes 100 offscreen hosts alternating layouts. Weak references showed zero live hosts after each batch of 25 on both builds. Process footprint in KiB at cycles 25, 50, 75 and 100 was 27152, 27216, 27328, 27408 on Build 44 and 27216, 27328, 27408, 27264 on Build 45. The meter was disabled throughout this panel test. These short measurements cannot establish long-term memory use or a reduction in memory use.

## Build 42 · Quiet panel benchmark

Run `./Tests/run-live-readonly.sh --performance` separately from the normal five-cycle check. The benchmark uses fresh defaults, processing enabled with no saved routes, four fixed synthetic active applications, live read-only device discovery and an offscreen SwiftUI view. The backend rejects application taps. Each phase has a two-second warmup and a requested 16-second sample. Use elapsed times for comparisons because macOS can coalesce wakes.

The two harnesses ran concurrently on the same Mac. CPU is a percentage of one core, computed from Mach ticks converted with the host timebase. Notifications count model `objectWillChange` events.

| Phase | Build | Seconds | Scans | Notifications | CPU | Interrupt wakeups | Footprint, KiB (start → end) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Closed | 41 | 16.77 | 23 | 23 | 0.205% | 26 | 7728 → 7728 |
| Closed | 42 | 16.77 | 3 | 0 | 0.029% | 7 | 8016 → 7904 |
| Open offscreen | 41 | 16.68 | 23 | 23 | 1.156% | 29 | 21920 → 21936 |
| Open offscreen | 42 | 16.47 | 22 | 0 | 0.244% | 31 | 21568 → 21568 |

These short samples exclude real playback, meters and compositing. They do not establish energy savings or a memory trend. A separate 25-second sample of the running Build 42 process measured 1.54% of one core and about 31.6 MiB physical footprint. The user's saved settings were left intact. The slower cadence does not apply when enabled with saved custom routes.

## Build 41 · Simulated route transitions

Run `./Tests/run-route-dsp.sh`. In the controller tests the default changes during startup and returns before the next scan. An intervening volume edit must leave the route silent. The scan must restore gain using the original tap. A second test follows a mixed bridge path through an unreadable owner, missing output data, confirmed ordinary playback and process exit. It checks application tap and monitor attempts. Separate policy assertions check the process exclusions supplied to software volume.

These tests simulate HAL observations. Hardware checks still need to cover the timing of real device changes, microphone continuity and audible playback.

The environment and inventory below describe the earlier run.

## 2026-12-03

This page records the initial engineering baseline. See [the latest stage record](阶段复核.md) for current results and remaining manual checks.

## Result and environment

**Build/launch/offline tests pass; the real two-app audio gate has not passed.** No system audio recording permission was granted or bypassed. No tap/aggregate audio session was started by the agent. The optional synthetic sources were built but not played. A locally running process proves the bundle launches; it does not prove the popup looks correct or any sound is processed.

Host: the test Mac, Apple Silicon arm64, system-reported macOS 27.2.1 (26B131), Mac mini with 64 GiB RAM. Xcode 27.2 (27B52), Swift 6.4.2, SDK 27.2; product minimum deployment macOS 26.0. No physical Bluetooth headset or USB DAC was tested. Device inventory contained Mac mini speakers plus Loopback Audio, MiRemoteV 2ch and Splashtop Remote Sound. The three existing virtual outputs advertise inputs and are intentionally unsupported in v0.1. Only an output-only speaker route is presently a candidate for this implementation.

Existing FineTune and remote-audio components were observed in the read-only inventory and left untouched. Tests must not silently alter them; their presence can confound audio comparisons. No global device/default/volume setting, login item, system extension, background upload or publication was changed.

## Actual checks and evidence

| Check | Actual result | Evidence / limit |
|---|---|---|
| Local build, arm64, min macOS 26, Swift 6 strict concurrency | PASS | `./scripts/check.sh`; `build/check.log`; ad-hoc bundle signature verified. No third-party packages. |
| Final bundle startup from `.app` path | PASS, process observed | `open -n build/AppMixer.app`, `pgrep -x AppMixer`. Repeated no-processing launches also used for measurements. No normal UI quit was verified. |
| Private HAL device/process discovery | PASS, read-only | `--inventory`; `build/final/inventory.txt`. Output IO active is not proof of audible/nonzero audio. |
| DSP and route decisions using production source | PASS | `./Tests/run-route-dsp.sh`, `build/final/route-dsp.log`; source in `Tests/RouteAndDSPChecks.swift`. No devices opened. |
| DSP details | PASS offline | Packed format validation, interleaved/planar stereo, channel offsets, null-input zero output, one-sided L and R, independent render states, zero-gain first buffer, slew, mute/unmute volume restoration, counter semantics. No hardware, latency or acoustics claim. |
| Route details | PASS pure model | Explicit UID missing waits; reconnect resolves by UID with new HAL ID; same-name devices do not alias; follow-system changes; saved mute/volume roundtrip; default customization predicate. No lifecycle fault injection or real disconnection. |
| Final app EN/ZH resource selection and English fallback | PASS | `./scripts/check-localization.sh`; `build/final/localization.log`; 70 complete keys plus localized InfoPlist. Permission, status/error and AX template substitution checked using a no-UI diagnostic flag on final app binary. |
| Locale-aware percentage | PASS | en/zh 37%; fr_FR 37 + nonbreaking space + %. App/device names remain unchanged parameters. |
| Extended pseudo-localization compilation | PASS, resource/probe only | Same script compiles a temporary extended catalog and substitutes long names without literal placeholders. This is not an actual layout/VoiceOver test. No pseudo language ships in the app. |
| Actual popup, keyboard focus, VoiceOver, light/dark, reduced transparency, right edge/multiple displays | NOT VERIFIED | Computer Use requested access to AppMixer and timed out while its access card remained pending. No alternative automation bypass was used. |
| Two apps independently attenuated, muted and routed through Core Audio | NOT VERIFIED | Requires user's system audio permission and manual/assisted real `.app` experiment. Only one supported output is present. |
| Permission refusal/revocation and retry | NOT VERIFIED on OS | Error paths and desired/observed distinction implemented; real prompt not exercised. |
| Headphone disconnect, sleep/wake, helper restart, default change, pause/resume | NOT VERIFIED on hardware | Pure missing-UID rule passes. Full scenarios below remain open; duplex headset support itself is currently blocked. |
| Cleanup failure / IO callback in flight | NOT FAULT-INJECTED | Code checks unregister, in-flight counter and resource destruction; uncertain memory quarantined and new routes blocked. Real HAL failures remain an acceptance gap. |

## Performance measurement actually performed

Scenario: processing disabled, no tap/aggregate created, popup closed, existing audio tools left running. Process CPU time delta from `ps` divided by monotonic elapsed wall time; **100% means one full CPU core**, not all-core capacity. RSS is the macOS `ps` KiB value. CPU time has 0.01 s resolution. `scripts/compare-idle.py` reopens each task-owned app with a clean environment, warms for five seconds, then samples for twenty seconds; it refuses to stop an AppMixer outside this task or when processing is explicitly enabled.

| Build | Warmup | Measured elapsed | Process CPU delta | One-core CPU | RSS range |
|---|---:|---:|---:|---:|---:|
| Archived initial main-thread implementation | 5 s | 20.413 s | 0.69 s | 3.380% | 81,472–84,208 KiB |
| Actor/cached-identity implementation | 5 s | 20.400 s | 0.25 s | 1.226% | 82,048–84,800 KiB |

Evidence: `build/baseline/idle-controlled.json`, `build/final/idle-controlled.json`; initial source and binary in `build/baseline/`. This is one local sequential comparison, not statistical benchmarking or a general battery/latency claim. Other processes were not frozen. Initial indicative runs without equalized warmup measured 3.003% and 1.226%; those remain separately named `idle.json` and are not the controlled comparison. `idle-with-profiler.json` overlapped instrumentation and is excluded from comparison.

Instruments templates were actually available via `xcrun xctrace list templates`. Separate eight-second **Time Profiler** traces yielded 275 baseline and 109 revised sample rows. The baseline contained repeated `HAL.owner` identity lookup frames; the later selected table did not. The snapshot/path change is consistent with the intended removal of repeated identity reads; sample-row count is not an inclusive-time attribution. Tables: `build/baseline/time-profile.xml`, `build/final/time-profile.xml`.

An eight-second **SwiftUI** recording of the revised, closed popup yielded zero `swiftui-updates` rows (`build/final/swiftui-updates.xml`, `profile-summary.json`). That is expected for this scenario and says nothing about open-panel dragging performance. **No playback-takeover or fast-slider CPU/UI result was measured.** Those need audio permission and GUI access; no synthetic throughput number substitutes for them.

Full Instruments traces can include process environments. The first full TOC exposed environment metadata; it was not retained as a deliverable. Only selected non-environment tables are kept, and later launches used a clean environment. `scripts/profile-idle.sh PID NEW_OUTPUT_DIRECTORY` reproduces sequential CPU/Time Profiler/SwiftUI capture and removes the temporary full traces. No recordings contain PCM audio. `build/final/measured-binary.sha256` identifies the pre-final-audit measured executable; final additional pending-route/in-flight cleanup guards have been compiled/tested but not profiled. The no-session idle path is unchanged by those guards, but the final byte-identical binary was not remeasured.

Workflow references: [WWDC26 profile/fix/verify](https://developer.apple.com/videos/play/wwdc2026/268/) and [WWDC25 SwiftUI Instruments](https://developer.apple.com/videos/play/wwdc2025/306/). New instruments were a local measurement tool; the product did not acquire a macOS 27 API dependency.

## Minimal next human acceptance

1. **GUI and access.** If desired, allow Computer Use to inspect AppMixer using its pending access card; this is separate from macOS audio recording permission. Open the final `.app`, click its real menu-bar icon. Confirm the A rows, fixed practical slider width, single percentage, mute restoration, native output menu and real app names. Test Tab/Shift-Tab, arrows, Space, Command-Q, VoiceOver names/values; separately inspect EN/ZH, long pseudo labels, dark/light, reduced transparency and right-edge/multi-display behavior. Do not change global accessibility/display preferences without the user's choice.
2. **Real two-app prototype gate.** Open Tone A/B, click Play in each, first keep output volume comfortable. Set 25%/75% in AppMixer; accept its explanation and personally grant/deny the OS system audio recording prompt. Verify A changes never affect B. Mute A, edit its stored volume while muted, unmute and confirm restored value. Inspect first buffers/subjective onset at safe low source amplitude. Refusal must not look applied; then grant/reopen/retry as macOS requests. No microphone permission should appear.
3. **One-output lifecycle.** Restore defaults and confirm original playback and release of our private resources; reapply settings, pause ≥8 minutes, resume, restart source/helper, sleep/wake and quit normally. Check R01/R02/R05/R06/R09 in EVIDENCE; no unbounded retry, stale success or first-sound spike. A renderer counter is insufficient: verify actual destination output/listening.
4. **A second supported output is required.** Cross-route A/B, change system default while one follows and the other is explicit, disconnect the explicit output, then reconnect. The build must request source mute and wait rather than actively selecting speakers. Manually choosing Follow System is allowed. Current duplex/BT outputs are rejected, so BT A/V sync, AirPods phone switching, headset profile change and USB-DAC live-rate tests cannot pass yet; implement/verify stream provenance before attempting them.
5. **Performance under real use.** With the same sources/device and safe signal, measure 20 s no takeover, 20 s two-app rendering and 20 s repeated slider drag using Time Profiler/SwiftUI. Record actual CPU, update durations, glitches and environment. Compare audible output with application disabled; do not publish universal latency from a subjective report.

The strict “prototype verified before daily UI” gate was not met because permission and supported hardware were unavailable. UI integration was completed as a reviewable preview while that gate remains open. Do not call the app daily-use ready or claim zero leakage. The coordinating thread can continue in this same environment after the access/permission step; no work needs to be recreated.
