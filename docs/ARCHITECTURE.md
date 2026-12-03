# Architecture and retrospective — 0.1

## Boundaries and ownership

```text
SwiftUI MenuBarExtra(.window) / AppRow
        ↕ MainActor, value snapshots and explicit user intent
MixerModel (@MainActor): UI state, preferences, revision, debounced persistence
        ↕ asynchronous requests / immutable Sendable snapshots
AudioController actor: HAL listeners, discovery, routing, failure policy, all session handles
        ↕ atomic target gain / atomic counters only
HAL-owned IO thread → AudioDSP.c: preallocated state, Float32 channel copy, 10 ms gain slew
```

The UI remains ObservableObject to avoid an unrelated migration. Its state is explicitly MainActor-isolated. The target uses Swift 6 strict concurrency and explicit isolation rather than default MainActor isolation across the entire target: the same small build contains the non-UI audio owner, and implicit isolation must not leak into it. C is compiled separately. This follows the separation between UI and concurrent work in [WWDC25 concurrency](https://developer.apple.com/videos/play/wwdc2025/268/) and [SwiftUI concurrency](https://developer.apple.com/videos/play/wwdc2025/266/).

One actor owns all HAL handles. Audio transitions have no `await` inside them, so start/stop/route/exit operations do not interleave. System device/default/process listeners enqueue notifications to that owner; a 750 ms scan refreshes process output-IO state and serves as listener fallback. Requests carry a revision; snapshots carry a separate monotonic sequence so stale same-revision events cannot overwrite newer results. MainActor changes only unequal snapshot values. Persisted volume is debounced 250 ms. Identity lookup is cached by process-object ID, PID and raw Bundle ID, then pruned when objects disappear.

`NSApplicationDelegate` receives the model at app construction, not when the popup first opens. Normal termination returns `.terminateLater`, awaits actor cleanup, then replies. Sleep requests source mute and releases output IO; wake refreshes current hardware. Abnormal process termination relies on HAL's process-private resource lifetime and is not certified as silent.

## Tap, format and realtime boundary

For each customized, identified app, the actor creates an inclusion-only private stereo process tap and a private aggregate containing one chosen output. It never writes the system default device. No global tap, installed driver or microphone capture path exists. The implementation was authored from the [Apple tap sample documentation](https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps); no competitive source or PR patches were fetched.

Format gates check the tap's own ASBD against the aggregate stream; PCM Float32 must be packed, native endian, one frame per packet, with consistent byte counts. Output channels must be contiguous from channel 1 and total exactly two; stream configuration is checked against the callback layout. Unknown layouts fail visibly. The callback handles interleaved/planar stereo and zeroes output first. One silent side does not suppress the other side.

A key review correction: matching ASBD alone cannot prove a physical input is the tap. This preview therefore rejects output devices with input streams **before** creating the aggregate and requires exactly one aggregate input. Double-checking unique ASBD and channel layout is additional validation, not a substitute for stream provenance. Duplex/Bluetooth support remains blocked until a public, verified mapping or another validated playback design exists. See the local SDK `AudioHardware.h` descriptions of `kAudioDevicePropertyStreamConfiguration` and `kAudioDevicePropertyIOProcStreamUsage`; disabled stream buffers remain present with NULL pointers. Physical input stream use is disabled explicitly as well.

The C callback does not allocate, lock, log, call Swift, create Task/await, or touch UI. Render state is allocated on the control side; target gain and counters are C11 atomics whose lock-free property is checked before start. A 10 ms bounded linear slew changes gain; initial gain starts at zero. It copies source frames to the output provided by the same aggregate IO cycle. No samples are retained after that cycle. There is no separately scheduled realtime worker, so Audio Workgroups would add no useful scheduling relationship; the HAL already owns the callback thread.

Cleanup order is: set atomic gain to zero → request AudioDeviceStop → unregister IOProc → confirm zero in-flight callbacks → free C context → destroy aggregate → destroy tap. Aggregate destruction is asynchronous in the SDK, so it is not the callback ownership barrier. A failed IOProc unregister retains its context, quarantines the session, and blocks new routes. A cleanup failure cannot lead to a second engine layered over an uncertain callback. The retained allocation dies with the process. Unregister/destruction results govern release; a Stop failure is superseded only by successful unregister and a zero in-flight count; [AudioDeviceStop](https://developer.apple.com/documentation/coreaudio/audiodevicestop(_:_:)) and [AudioDeviceDestroyIOProcID](https://developer.apple.com/documentation/coreaudio/audiodevicedestroyioprocid(_:_:)) define the relevant operations. Fault injection and true device-removal cleanup still require verification.

## Desired versus observed state and failure policy

Preferences are desired state, keyed by Bundle ID and device UID. UI labels never infer state from translated text. `activeRouteIDs` means output-buffer rendering was observed; the status explicitly says physical device playback has not been verified. Input energy, callbacks and saved configuration are not acoustic success.

A route failure is keyed by processes, target UID/ID, output format and active-IO state; volume dragging does not reset it. A new topology or manual retry permits a fresh attempt. Stalled rendered-frame progress gets at most one same-route recovery after four seconds, then a visible paused/error state. This does not detect every acoustic failure when buffers continue to advance. No silence-based gate is used.

After two seconds of inactive output IO, the output aggregate is released while the customized app's tap retains its source-mute request. On resume it rebuilds the chosen route with the saved gain before playback starts. This is a mitigation for idle device retention and onset blasts, not a hardware-tested guarantee. Process membership updates modify the existing tap description rather than destroying a live tap first. Unknown WebKit ownership is excluded instead of merged speculatively.

An explicit missing UID resolves to wait, never to the default speaker. The source is requested muted while waiting, even before a new output can be opened. Restore-default/pause/quit are deliberate releases. OS-side fallback, permission revocation and newly created processes before discovery remain leakage gaps. macOS 26 tap `bundleIDs` / `processRestoreEnabled` are possible targeted follow-ups; this preview does not enable raw helper Bundle-ID restoration because shared WebKit identities may belong to multiple host apps.

## Native UI and localization

The A layout uses native Slider/Button/Menu and MenuBarExtra(.window), system text/material and separators, no imitation system menu bar or glass rendering. App/device names come from macOS and are not translated. Slider width stays 180 pt; device menu is fixed at 118 pt; long text truncates with complete help and accessibility values. System rendering is used in line with [WWDC25 native design](https://developer.apple.com/videos/play/wwdc2025/323/); labels supplement native accessibility following [WWDC24 SwiftUI accessibility](https://developer.apple.com/videos/play/wwdc2024/10073/). Runtime keyboard/VoiceOver and appearance verification remains open.

`Localizable.xcstrings` and `InfoPlist.xcstrings` compile into en/zh-Hans `.lproj` resources. English is the development/fallback language. Complete sentences with positional parameters are translated as units, and `.percent` formatting respects the locale. No display string is a routing identifier or state discriminator. Resources and APIs follow [WWDC25 localization](https://developer.apple.com/videos/play/wwdc2025/225/) and [String Catalog documentation](https://developer.apple.com/documentation/xcode/localizing-and-varying-text-with-a-string-catalog). Japanese and Traditional Chinese are not claimed supported; an unsupported language falls back to English.

## Measured change and what remains

The first implementation placed synchronous HAL calls in the UI model and published unchanged arrays on every scan. A measured idle Time Profiler sample included repeated identity/bundle lookup. Moving lifecycle work into AudioController, caching identity and suppressing unchanged snapshots reduced observed idle one-core CPU from 3.380% to 1.226% in one 20-second comparison with equal five-second warmups. This is a small uncontrolled local comparison, not a general power claim or proof of UI responsiveness. Details and raw non-environment sample tables are in VALIDATION.

The method follows [WWDC26 profile/fix/verify](https://developer.apple.com/videos/play/wwdc2026/268/) and [WWDC25 SwiftUI Instruments](https://developer.apple.com/videos/play/wwdc2025/306/): identify a reproducible case, inspect it, change a specific boundary, then repeat it. Those sessions informed the workflow; no macOS 27-only product API was introduced.

The main acceptance gap remains the requested two-app real tap experiment. No permission was granted or bypassed, so the GUI and audio code were integrated as an engineering preview while the high-risk hardware gate stays **open**. Do not promote this build to daily-use status before the manual checks pass. No PR, publish, login item or external deployment was created.

Build 2 supersedes the earlier ordering and Stop-failure descriptions above. See [the 0.1.1 route audit](ROUTE-AUDIT-0.1.1.md) for the revision gate, permanent callback fence, explicit-source retention and conservative cleanup policy.
