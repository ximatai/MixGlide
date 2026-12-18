# Architecture and retrospective

## Application updates

`AppDelegate` owns one [UpdateController](../Sources/UpdateController.swift) for the application lifetime. The panel and settings observe it. Sparkle owns scheduling, consent, skipped versions and the last check date. No update preferences or network work run through the mixer or its audio controller. Background offers add a menu action without bringing a window forward. The existing meter warning takes priority for the badge.

A download can outlast a change in playback. Just before relaunch the updater reads the current audio-use state through a closure. The user can defer the restart. A confirmed update uses the ordinary termination request, which flushes pending preferences and waits for the audio controller to shut down before replying to AppKit. Local builds never start the updater. See [release signing and rollout](RELEASE.md) for the separate distribution step.

## MixGlide 0.3.0 · WebKit host discovery

HAL first checks whether a WebKit service is embedded in a matching app. A shared service can also be identified by the optional macOS responsibility lookup isolated in [WebKitHost.swift](../Sources/WebKitHost.swift). The lookup is undocumented and dynamically resolved. A regular running app, matching bundle metadata and the same responsible PID before and after reading the host are required. A missing symbol or an invalid or changed host leaves the service unresolved. The mixer never selects a browser based on which window is frontmost, which device is playing or which browsers are running.

WebKit mappings are refreshed on every inventory, even when both the PID and the Core Audio object ID remain the same. Ordinary app identities retain their cache. Confirmed transfers use the same controller handoff described below. A missing host is still distinct from a transfer. The process tree walk remains removed, and the app retains its sandbox and Hardened Runtime.

## MixGlide 0.2.1 · Audio process ownership

A live Core Audio object can be absent from an app's group either because its owner is unknown or because another app now owns it. Only the second observation confirms a transfer. Before starting or extending any application route, `AudioController` removes confirmed transfers from their previous taps. It keeps siblings whose identity is temporarily unreadable. The last transferred member retires that tap.

When the old tap rejects an update or cleanup is uncertain, the controller checks both active and quarantined sessions for conflicting membership. A receiving route that only covers part of its app waits with its output stopped. A later successful scan can complete the handoff. Failed cleanup can still require quitting MixGlide. The controller never infers a browser from a shared WebKit process, and no ownership lookup runs in the realtime callback.

## Build 54 · Web audio

For a WebKit client, HAL checks the same PID through NSRunningApplication and SecCodeCopyPath. The running application must be live and regular. confirmedWebHost requires an embedded XPC whose enclosing app matches the application URL and bundle identifier. Shared system helpers retain separate unresolved identities. A running browser or a common output device cannot establish ownership.

PanelAppVisibility collapses informational unresolved rows into one flag after applying the usual visibility rules. Route warnings stay visible. The controller still receives the full inventory for ownership changes and held sessions.

## MixGlide · Build 51

The Xcode target uses App Sandbox and Core Audio input for process taps. The public HAL bundle ID and NSRunningApplication identify direct clients. A helper's own code location can identify the containing app. Shared WebKit XPC clients remain isolated and read-only when the host cannot be established. The old private process lookup and process tree walk are gone.

The local beta adds review and diagnostics commands with `LOCAL_BETA`. The upgrade script passes the predecessor's v1 preferences to this sandbox over stdin once, after normal shutdown. BetaHandoff filters and renames the fields, leaves an existing MixGlide domain alone, and excludes positive processing consent. The script verifies persistence in a second process. Only the local installer reads the legacy domain. Release archives do not include the handoff or screenshot commands.

The menu bar dot reflects actual audio resources in AudioController. Held or quarantined routes and uncertain cleanup keep it visible. A request alone does not. The view subscribes to changes in a single flag so it can remain accurate while the popover is closed. Meter polling does not update the icon.

## 0.2.0 · Panel lifetime and routing retries

AppDelegate opens and closes MixerPanelSession with the popover and closes it on shutdown. The session owns output observation and meter visibility. SwiftUI may release a previous panel after its successor opens. Its disappearance must leave the current session intact. Tests/LiveReadOnly.swift exercises this ordering with live output discovery and processing disabled.

MixerModel uses MeterSubscription to send a new generation only when the panel is visible with live levels enabled or that demand ends. AudioController rejects stale generations and combines peaks from rendering routes with read-only monitors. It computes the excluded process set before passing discovery results to MeterMonitors, which synchronously owns monitor reuse, start failures and cleanup on the same actor. A process overlap excludes the whole app. Reordering the same process IDs keeps the monitor. A new panel session clears failed attempts but retains unconfirmed closes until shutdown.

Routing attempts distinguish explicitly selected device UIDs even when the devices cannot be resolved. A completed reset clears stale failure and recovery state for a non-quarantined app. Edits that depend on a changed system default wait for a fresh device scan. When the default changes during startup, AudioController holds the follow-system session without recording a failed attempt. A complete scan can then resume the route even if the original output has already returned. Format, identity and source-mute verification failures still follow the existing failure path.

AudioManagementPolicy retains bridge evidence for previously identified live processes during incomplete device and ownership scans. A confirmed ordinary output or process exit clears the evidence. Missing device data alone never marks a new app as a bridge. The software master keeps excluded process IDs while ownership is unknown. An app tap can release a process now assigned to a protected or ignored owner.

## 0.1.16 · Application routing and recovery

- MixGlide.swift owns the application lifecycle. MixerPanel.swift owns the popover, focus and keyboard routing. AppRow.swift owns row controls, live levels and issue details.
- MixerPreferencesStore uses the MixGlide prefix and retains v1 data formats and pin migration. MixerModel owns debouncing and shutdown flush. Its enabled preference expresses intent only.
- AudioController owns all application sessions. AudioRouteBackend supplies discovery, layout validation and application session creation. SoftwareOutputBackend supplies device checks and a separate exclusion tap for software volume. Both session interfaces are synchronous and actor-confined. The C callback never crosses these interfaces.
- RouteRetry merges per-app IDs across queued work, with all-app requests taking precedence. RouteRecovery tracks failed and previously restarted apps. A scoped retry leaves unrelated unchanged attempts locked. A changed device or process list still triggers ordinary re-evaluation. Neither retry scope can remove quarantine entries.
- The idle hold and stalled-render watchdog use a monotonic clock. Tests/ControllerChecks.swift injects synthetic devices, failures, stalled sessions and elapsed time. No listener registration or real system tap is required for these tests.
- RouteObservations publishes notices and observed render IDs together. Output edits invalidate only the edited render ID. On discovery failure, the UI receives a copy with unknown device status while existing safety warnings remain visible. The actor keeps the original failure evidence for recovery.
- MixerSettingsView shares the existing StartupOptions instance. Its window owns no audio sessions. Registration and approval still use the existing Service Management guards. Diagnostic copying only runs on a button press.

## Boundaries and ownership

```text
AppKit NSStatusItem / NSPopover → SwiftUI MixerPanel / AppRow
        ↕ MainActor, value snapshots and explicit user intent
MixerModel (@MainActor): UI state, preferences, revision, debounced persistence
        ↕ asynchronous requests / immutable Sendable snapshots
AudioController actor: HAL listeners, discovery, routing, failure policy, all session handles
        ↕ atomic target gain / atomic counters only
HAL-owned IO thread → AudioDSP.c: preallocated state, Float32 channel copy, 10 ms gain slew
```

The UI remains ObservableObject to avoid an unrelated migration. Its state is explicitly MainActor-isolated. The target uses Swift 6 strict concurrency and explicit isolation rather than default MainActor isolation across the entire target: the same small build contains the non-UI audio owner, and implicit isolation must not leak into it. C is compiled separately. This follows the separation between UI and concurrent work in [WWDC25 concurrency](https://developer.apple.com/videos/play/wwdc2025/268/) and [SwiftUI concurrency](https://developer.apple.com/videos/play/wwdc2025/266/).

One actor owns all HAL handles. Audio transitions have no `await` inside them, so start/stop/route/exit operations do not interleave. Device, default-output and process listeners share one pending full scan. The actor clears the pending flag before reading HAL, so notifications during enumeration schedule another pass. Sleep suspends the fallback timer and skips queued inventory reads. Wake scans immediately. During normal operation, the fallback timer normally samples process output every 750 ms. ScanCadence selects a 5 s interval with 500 ms tolerance when both windows are closed, software volume is absent, the revision is settled and processing is either disabled or has no saved custom app routes. Enabled processing with even one saved route retains the 750 ms fallback, including while that app is offline. Opening either surface requests a scan immediately. Requests carry a revision; snapshots carry a separate monotonic sequence so stale same-revision events cannot overwrite newer results. The main actor keeps the newest process activity deadline without notifying views on each timestamp renewal. Only the open panel needs activity changes. Its expiry task rechecks the latest deadline before clearing a badge, so a renewal during the wait keeps the badge visible. MixerPreferenceWriter coalesces route edits for 250 ms and flushes pending changes at shutdown. A mute or scene edit preserves a pending device-memory write. Opt-in and removal immediately save the current memory table and supersede any older queued copy. An untouched table is never rewritten on exit. Identity lookup is cached by process-object ID, PID and raw Bundle ID, then pruned when objects disappear.

`NSApplicationDelegate` receives the model at app construction, not when the popup first opens. Normal termination returns `.terminateLater`, awaits actor cleanup, then replies. Sleep requests source mute and releases output IO; wake refreshes current hardware. Abnormal process termination relies on HAL's process-private resource lifetime and is not certified as silent.

## Tap, format and realtime boundary

For each customized, identified app, the actor creates an inclusion-only private stereo process tap and a private aggregate containing one chosen output. Per-app routing does not change the system default. The separate system output menu can change the default media device. Optional software volume uses a device-scoped exclusion tap. No installed driver or microphone capture path exists. The implementation was authored from the [Apple tap sample documentation](https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps); no competitive source or PR patches were fetched.

Software volume starts with the original output unmuted and the renderer silent. Only a nonzero signal from the device tap can activate it. That tap excludes individual routes, MixGlide itself and protected processes. At 450 ms, if all observed playback on this output already has individual routes and no signal arrived, the controller closes the tap and suggests using another app. Uncertain sources get the full three seconds. Checks run independently of panel timers and carry the current request token. Cancellation and retries invalidate older checks. A failed tap release always takes precedence over playback guidance.

Format gates check the tap's own ASBD against the aggregate stream; PCM Float32 must be packed, native endian, one frame per packet, with consistent byte counts. Output channels must be contiguous from channel 1 and total exactly two; stream configuration is checked against the callback layout. Unknown layouts fail visibly. The callback handles interleaved/planar stereo and zeroes output first. One silent side does not suppress the other side.

Per-app mixing automatically evaluates Bluetooth and USB devices with one mono input and one stereo output. The private aggregate must contain the selected device and the expected tap UID, a single active sub-tap, a matching mono stream and a distinct stereo tap. The IOProc enables only the tap. Stream usage is read back before and after starting. Each callback requires a NULL physical input slot and the expected stereo buffers. A mismatch fences output before sample access. The controller records the fault for the app and device, including when the last callback finishes during teardown. Sleep, pausing and layout changes preserve this block. Explicit retry clears it and reruns all checks. Software master volume remains restricted to a single output-only stereo stream.

System input controls use device metadata and writable input properties. The microphone hotkey temporarily observes the default input even when the panel is closed. Feedback uses a nonactivating panel and confirms the requested state against the same device token. Rapid reversals wait through the confirmation window to avoid reporting the old value as success. A device change cancels confirmation. No input audio session is created by the controls.

The C callback does not allocate, lock, log, call Swift, create Task/await, or touch UI. Render state is allocated on the control side; target gain and counters are C11 atomics whose lock-free property is checked before start. A 10 ms bounded linear slew changes gain; initial gain starts at zero. It copies source frames to the output provided by the same aggregate IO cycle. All four Capsule styles share one analysis path while Live Levels is on and the panel is visible. Only app IDs displayed by the panel request FFT windows. This demand does not change routing or the monitor inventory. For these IDs the callback copies pre-gain stereo pairs into a sample-rate-sized ring of 8,192 to 65,536 frames. The producer overwrites old samples without waiting. The consumer reads the latest window and discards it if a concurrent wrap touched its samples. The controller copies these windows for a separate analysis actor, which applies a Hann window, computes a complex FFT and combines mirrored powers into 60 logarithmically spaced levels. No raw samples enter the views, files or diagnostics. The waveform uses all 60 levels. Bottom Gradient, Glowing Outline and Soft Glow group them into 12, 6 and 3 regions respectively. Changing Capsule styles does not reopen the tap. Closing the panel, disabling Live Levels or choosing Classic stops the copy and releases the ring on the control side after any in-flight copy. Classic uses scalar peaks with a timed peak marker. There is no separately scheduled realtime worker, so Audio Workgroups would add no useful scheduling relationship; the HAL already owns the callback thread.

Cleanup order is: set atomic gain to zero → request AudioDeviceStop → unregister IOProc → confirm zero in-flight callbacks → free C context → destroy aggregate → destroy tap. Aggregate destruction is asynchronous in the SDK, so it is not the callback ownership barrier. A failed IOProc unregister retains its context, quarantines the session, and blocks new routes. A cleanup failure cannot lead to a second engine layered over an uncertain callback. The retained allocation dies with the process. Unregister/destruction results govern release; a Stop failure is superseded only by successful unregister and a zero in-flight count; [AudioDeviceStop](https://developer.apple.com/documentation/coreaudio/audiodevicestop(_:_:)) and [AudioDeviceDestroyIOProcID](https://developer.apple.com/documentation/coreaudio/audiodevicedestroyioprocid(_:_:)) define the relevant operations. Fault injection and true device-removal cleanup still require verification.

## Desired versus observed state and failure policy

Preferences are desired state, keyed by Bundle ID and device UID. UI labels never infer state from translated text. `activeRouteIDs` means output-buffer rendering was observed; the status explicitly says physical device playback has not been verified. Input energy, callbacks and saved configuration are not acoustic success.

A route failure is keyed by processes, target UID/ID, output format and active-IO state; volume dragging does not reset it. Bluetooth selection waits at least 450 ms for a fresh scan. Transient startup failures allow three retries on fresh scans after delays of 0.5, 1.5 and 3 seconds. Format changes on the same endpoint do not replenish this budget. Choosing another endpoint or manually retrying starts a new attempt. Stalled rendered-frame progress gets at most one same-route recovery after four seconds, then a visible paused/error state. This does not detect every acoustic failure when buffers continue to advance. No silence-based gate is used.

After two seconds of inactive output IO, the output aggregate is released while the customized app's tap retains its source-mute request. On resume it rebuilds the chosen route with the saved gain before playback starts. This is a mitigation for idle device retention and onset blasts, not a hardware-tested guarantee. Process membership updates modify the existing tap description rather than destroying a live tap first. Unknown WebKit ownership is excluded instead of merged speculatively.

When HAL still lists a tracked process object but cannot identify its app, both follow-system and explicit routes hold the existing tap and stop output. This also covers an incomplete helper list. A later scan can reuse the tap once ownership is resolved. A confirmed exit, reset, pause or opt-out allows cleanup. The controller tests exercise this lifecycle with simulated hardware.

An explicit missing UID resolves to wait, never to the default speaker. The source is requested muted while waiting, even before a new output can be opened. Restore-default/pause/quit are deliberate releases. OS-side fallback, permission revocation and newly created processes before discovery remain leakage gaps. macOS 26 tap `bundleIDs` / `processRestoreEnabled` are possible targeted follow-ups; this preview does not enable raw helper Bundle-ID restoration because shared WebKit identities may belong to multiple host apps.

## Native UI and localization

The A layout uses native Slider/Button/Menu inside a single AppKit status-item popover, system text/material and separators, no imitation system menu bar or glass rendering. App/device names come from macOS and are not translated. Slider width stays 180 pt; device menu is fixed at 118 pt; long text truncates with complete help and accessibility values. System rendering is used in line with [WWDC25 native design](https://developer.apple.com/videos/play/wwdc2025/323/); labels supplement native accessibility following [WWDC24 SwiftUI accessibility](https://developer.apple.com/videos/play/wwdc2024/10073/). Runtime keyboard/VoiceOver and appearance verification remains open.

`Localizable.xcstrings` and `InfoPlist.xcstrings` compile into en/zh-Hans `.lproj` resources. English is the development/fallback language. Complete sentences with positional parameters are translated as units, and `.percent` formatting respects the locale. No display string is a routing identifier or state discriminator. Resources and APIs follow [WWDC25 localization](https://developer.apple.com/videos/play/wwdc2025/225/) and [String Catalog documentation](https://developer.apple.com/documentation/xcode/localizing-and-varying-text-with-a-string-catalog). Japanese and Traditional Chinese are not claimed supported; an unsupported language falls back to English.

## Measured change and what remains

The first implementation placed synchronous HAL calls in the UI model and published unchanged arrays on every scan. A measured idle Time Profiler sample included repeated identity/bundle lookup. Moving lifecycle work into AudioController, caching identity and suppressing unchanged snapshots reduced observed idle one-core CPU from 3.380% to 1.226% in one 20-second comparison with equal five-second warmups. This is a small uncontrolled local comparison, not a general power claim or proof of UI responsiveness. Details and raw non-environment sample tables are in VALIDATION.

The method follows [WWDC26 profile/fix/verify](https://developer.apple.com/videos/play/wwdc2026/268/) and [WWDC25 SwiftUI Instruments](https://developer.apple.com/videos/play/wwdc2025/306/): identify a reproducible case, inspect it, change a specific boundary, then repeat it. Those sessions informed the workflow; no macOS 27-only product API was introduced.

The main acceptance gap remains the requested two-app real tap experiment. No permission was granted or bypassed, so the GUI and audio code were integrated as an engineering preview while the high-risk hardware gate stays **open**. Do not promote this build to daily-use status before the manual checks pass. No PR, publish, login item or external deployment was created.

Build 2 supersedes the earlier ordering and Stop-failure descriptions above. See [the 0.1.1 route audit](ROUTE-AUDIT-0.1.1.md) for the revision gate, permanent callback fence, explicit-source retention and conservative cleanup policy.

## 0.1.16 · Device preflight and route activation

HAL.outputLayout reads the input stream count and output metadata. OutputProfile checks configured channel count, consecutive start channels, packed native Float32 and sample rates. Software volume requires a single stereo stream. A failed read disables the device for app routing until the next valid observation. Aggregate and tap validation remain mandatory. The device fingerprint now includes the configured output channel count and each stream's starting channel.

AudioController.startRoute handles both initial preparation and the single watchdog restart. The DSP starts with zero gain. After start, the actor checks the session ID and UID, source mute request, current hardware fingerprint and, for following routes, the current default device. Only the current revision can commit gain. Failure uses the same hold and quarantine paths as other startup errors. This check narrows the change window without making hardware state atomic.

Tests/DSPStability.c exercises the production AMIOProc directly with separate render states, changing buffer lengths, gain steps, muted intervals, metering and a final fence. The test advances 60 seconds of synthetic frames per rate without using a real device or measuring wall-clock latency.

## 0.1.16 · Panel and per-device volume memory

MixerPreferencesStore tracks introduction dismissal separately from processing consent. Existing installs with a processing key skip the introduction. PanelAppVisibility keeps ordinary rows for eight seconds after the last active observation. A running pin or a live route failure can remain visible while idle. When a process disappears from Core Audio, the panel checks whether its host is still running before showing an idle pin or a recent row. Failed discovery keeps display identities without stale audio process handles. PinnedOrder places visible pins first in saved order for both display and keyboard navigation. Routing separately considers active and customized discovered clients, so hiding an idle row cannot release its mute or explicit output protection. Row states depend on route evidence and revision freshness. A safety warning takes precedence over a previous render.

VolumeSceneSource resolves the observed output for previews and undo. VolumeScenePreview prepares replacements only when every changed row still matches its reviewed volume, mute and selected output. AudioController retains final authority over process, device and route validation before applying the batch.

DeviceVolumeMemory stores a map of bundle IDs to per-output UID percentages under MixGlide.DeviceVolumes.v1. An empty inner map marks opt-in before a device is available. Ordinary volume edits and individual undo update the observed device record. Scene transactions, mute changes and route-only changes do not replace device values. Explicit device selection applies at most the current percentage; a separate named action revalidates the latest observation and pins the selected device before applying a recalled increase. Passive HAL changes do not change stored app gain. Clearing memory is independent of resetting the active route.

Tests run MixerModel against a simulated backend with hardware listeners disabled and an isolated UserDefaults domain. The design preview uses synthetic records and never registers a tap.
