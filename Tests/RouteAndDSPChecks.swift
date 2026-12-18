import CoreAudio
import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ condition: @autoclosure () -> Bool, _ description: String) throws {
    guard condition() else { throw CheckFailure(description: description) }
}

@main
enum RouteAndDSPChecks {
    static func main() async throws {
        await checkControllerRecovery()
        await checkSoftwareVerification()
        await checkDeviceRecovery()
        await checkHeadphoneStartup()
        await checkRouteActivation()
        checkMixerStore()
        try checkUpgrade()
        try checkProcessOwners()
        try checkSystemProcessVisibility()
        try checkApplicationOpening()
        await checkMixerExperience()
        checkScanCadenceAndObservations()
        try checkIssuePresentation()
        try checkVolumePercentInput()
        try checkProcessOutputActivity()
        try checkMeterPermissionFeedback()
        try checkAudioChangeHistory()
        try checkUndoOutputSafety()
        try checkVolumeSceneStorage()
        try checkVolumeScenePreviewAndUndo()
        try checkSceneExecutionIdentity()
        try checkExplicitOutput()
        try checkSupersededPreparation()
        try checkUnresolvedTapRetention()
        try checkHoldCleanupAfterMuteFailure()
        try checkDisconnectionPreference()
        try checkOutputFence()
        try checkSystemOutput()
        try checkMuteAndReset()
        try checkPinnedApplicationVisibility()
        try checkPinnedOrder()
        try checkLegacyPreferenceIdentity()
        try checkResetVolumePreservesOutput()
        try checkLocalDiagnosticPrivacy()
        try checkFloatFormatContract()
        try checkFirstBufferAndSingleChannelInput()
        print("PASS: pinned application persistence and visibility, legacy app identity, volume reset preserves explicit output")
        print("PASS: superseded B preparation cleanup, sticky scan/retry, unresolved source tap retention, hard output fence")
        print("PASS: explicit UID disconnect/reconnect, system default changes, persisted mute/gain, customization release predicate, Float32 format, first-buffer gain, single-channel signal and IO counters")
    }

    private static let speaker = OutputDevice(id: 10, uid: "speaker", name: "Built-in Output")
    private static let headset = OutputDevice(id: 20, uid: "headset", name: "Headphones")

    private static func checkUpgrade() throws {
        let domain = "local.mixglide.upgrade." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let app = "test.music"
        let scene = VolumeScene(id: UUID(), name: "Music", apps: [
            VolumeSceneApp(id: app, name: "Music", volume: 28, muted: true)
        ])
        let encoder = JSONEncoder()
        let route = Preference(volume: 33, muted: true, outputUID: "headphones", name: "Music")
        let old: [String: Any] = [
            "AppMixer.Preferences.v1": try encoder.encode([app: route]),
            "AppMixer.DeviceVolumes.v1": try encoder.encode([app: ["headphones": 36.0]]),
            "AppMixer.PinnedApplications.v1": try encoder.encode([app: PinnedApplication(name: "Music")]),
            "AppMixer.PinnedOrder.v1": [app],
            "AppMixer.IgnoredApplications.v1": ["test.ignore": "Ignore"],
            "AppMixer.VolumeScenes.v1": try encoder.encode([scene]),
            "AppMixer.Appearance.v1": ["layout": "classic", "palette": "dark", "percent": false],
            "AppMixer.SoftwareVolume.v1": Data(#"{"dac":{"volume":0.24,"muted":true,"resume":true}}"#.utf8),
            "AppMixer.PanelShortcutEnabled": true,
            "AppMixer.IntroductionDismissed.v1": true,
            "AppMixer.ProcessingEnabled": true,
            "AppMixer.Unrelated": "skip"
        ]
        defaults.set(7, forKey: "OtherKey")
        let count = try BetaHandoff.apply(old, to: defaults, domain: domain)
        let store = MixerPreferencesStore(defaults: defaults)
        try require(count == 9 && store.routes()[app] == route && store.loadPins().order.ids == [app]
                    && store.ignoredApps["test.ignore"] == "Ignore" && store.scenes() == [scene]
                    && store.deviceVolumes().volume(app, uid: "headphones") == 36
                    && store.softwareVolumes["dac"]?.volume == 0.24 && store.softwareVolumes["dac"]?.muted == true
                    && defaults.bool(forKey: "MixGlide.PanelShortcutEnabled")
                    && store.appearance == MixerAppearance(layout: .classic, palette: .dark, showPercent: false),
                    "Upgrade restores app, device, appearance, shortcut and scene preferences")
        try require(defaults.integer(forKey: "OtherKey") == 7 && defaults.object(forKey: "MixGlide.Unrelated") == nil
                    && !store.enabled && store.showIntroduction, "Do not infer consent or import unrelated keys")
        store.saveRoutes([:])
        let repeated = try BetaHandoff.apply(old, to: defaults, domain: domain)
        try require(repeated == 0 && store.routes().isEmpty, "Reinstall must not resurrect removed settings")
        let paused = try BetaHandoff.translated(["AppMixer.ProcessingEnabled": false])
        try require(paused["MixGlide.ProcessingEnabled"] as? Bool == false, "Preserve explicit pause")
        try require((try? BetaHandoff.translated(["AppMixer.PinnedOrder.v1": 0])) == nil,
                    "Unexpected property list types must not be imported")
        print("PASS: one-time sandbox preference handoff without processing consent, existing values protected")
    }

    private static func checkProcessOwners() throws {
        let helper = URL(fileURLWithPath: "/Applications/Browser.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
        let xpc = URL(fileURLWithPath: "/System/Library/Frameworks/WebKit.framework/XPCServices/WebKit.GPU.xpc")
        try require(HAL.containingApp(helper)?.path == "/Applications/Browser.app" && HAL.containingApp(xpc) == nil,
                    "Group nested helpers but never assign shared services by guessing their parent")
        let web = HAL.owner(pid: .max, fallback: "com.apple.WebKit.GPU")
        let row = AudioApp(id: web.0, name: web.1, url: web.2, processes: [426], active: true, sourceDevices: [])
        try require(!row.controllable && web.2 == nil, "Shared WebKit must remain unassigned")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = root.appendingPathComponent("Browser.app", isDirectory: true)
        let service = browser.appendingPathComponent("Contents/XPCServices/Media.xpc", isDirectory: true)
        try FileManager.default.createDirectory(at: service, withIntermediateDirectories: true)
        let identity = ["CFBundleIdentifier": "test.browser", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: identity, format: .xml, options: 0)
            .write(to: browser.appendingPathComponent("Contents/Info.plist"))
        try require(HAL.confirmedWebHost(application: browser, identifier: "test.browser", code: service)?.path == browser.path,
                    "The app and its embedded service agree")
        for candidate in [xpc, browser, root.appendingPathComponent("Other.app/Contents/XPCServices/Media.xpc")] {
            try require(HAL.confirmedWebHost(application: browser, identifier: "test.browser", code: candidate) == nil,
                        "Shared, direct or unrelated code must not establish a WebKit host")
        }
        try require(HAL.confirmedWebHost(application: browser, identifier: "test.other", code: service) == nil,
                    "A conflicting bundle ID is not proof of ownership")
        let source: pid_t = .max - 1, owner: pid_t = .max - 2
        let host = WebKitHost.Host(id: "test.browser", name: "Browser", url: browser)
        try require(WebKitHost.confirmed(source, responsible: { _ in owner },
                                        application: { $0 == owner ? host : nil })?.id == "test.browser",
                    "A stable responsible PID identifies the application of a shared service")
        try require(WebKitHost.Host(id: "test.other", name: nil, url: browser) == nil &&
                    WebKitHost.Host(id: "test.browser", name: nil, url: xpc) == nil,
                    "A mismatched app or a shared XPC cannot establish responsibility")
        for invalid: pid_t in [-1, 0, 1, source, getpid()] {
            try require(WebKitHost.confirmed(source, responsible: { _ in invalid }, application: { _ in host }) == nil,
                        "Invalid, system, self and mixer PIDs cannot own the service")
        }
        var current = owner
        try require(WebKitHost.confirmed(source, responsible: { _ in current }, application: { _ in
            current -= 1
            return host
        }) == nil && WebKitHost.confirmed(source, responsible: { _ in owner }, application: { _ in nil }) == nil,
                    "A changed or terminated host must remain unresolved")
        let cached = CachedProcessOwner(pid: source, rawBundle: "com.apple.WebKit.GPU", owner: web)
        let direct = CachedProcessOwner(pid: owner, rawBundle: "test.browser", owner: ("test.browser", "Browser", browser))
        try require(!cached.matches(pid: source, bundle: cached.rawBundle) &&
                    direct.matches(pid: owner, bundle: direct.rawBundle) &&
                    !direct.matches(pid: source, bundle: direct.rawBundle) &&
                    !direct.matches(pid: owner, bundle: "test.other"),
                    "Always recheck WebKit and reused PIDs while preserving direct app caching")
        try require(AudioManagementPolicy.isMixerApp("local.appmixer.prototype")
                    && AudioManagementPolicy.isMixerApp("com.aruistar.mixglide")
                    && !AudioManagementPolicy.isMixerApp("com.aruistar.mixglide.test")
                    && AudioManagementPolicy.isMixerOutput("local.appmixer.legacy")
                    && AudioManagementPolicy.isMixerOutput("com.aruistar.mixglide.aggregate.current")
                    && !AudioManagementPolicy.isMixerOutput("speakers"), "Exclude only the mixer's own devices and apps")
        print("PASS: embedded and shared WebKit ownership, changing host and cache invalidation, current and previous app exclusions")
    }

    private static func checkMeterPermissionFeedback() throws {
        let now = ContinuousClock.now
        var feedback = MeterPermissionFeedback()
        func check(_ second: Int, appID: String? = "music", monitoring: Bool = true,
                   samples: Bool = false, age: Int = 0) -> Bool {
            let time = now.advanced(by: .seconds(second))
            let apps = appID.map { [AudioApp(id: $0, name: $0, processes: [1], active: true, sourceDevices: [])] } ?? []
            let activity = ProcessOutputActivity(apps: apps, observedAt: time.advanced(by: .seconds(-age)))
            return feedback.needsGuidance(activity: activity, monitoring: monitoring, receivedSamples: samples, at: time)
        }
        try require(!check(0, appID: nil) && !check(7, appID: nil), "No activity, no guidance.")
        try require(!check(8) && !check(12), "Allow startup time even for a failed meter.")
        try require(check(13), "Sustained activity without buffers should offer help.")
        try require(!check(14, samples: true) && !check(21, samples: true), "Zero-level buffers count as recovery.")
        try require(!check(22) && !check(27, age: 3), "Expired activity cannot trigger guidance.")
        try require(!check(28) && !check(33, appID: "other"), "A different app gets a fresh grace period.")
        try require(!check(39, appID: "other", monitoring: false), "Stopping meters clears guidance.")
        try require(!check(40) && check(45) && !check(46, appID: nil), "Playback ending clears guidance.")
        print("PASS: meter guidance waits for sustained activity and clears on quiet buffers, idle or stale activity")
    }

    private static func checkVolumePercentInput() throws {
        let english = Locale(identifier: "en_US")
        let chinese = Locale(identifier: "zh_Hans_CN")
        let arabic = Locale(identifier: "ar_EG")
        let french = Locale(identifier: "fr_FR")
        let accepted: [(String, Locale, Int)] = [
            ("0", english, 0), ("100%", english, 100), ("０９", chinese, 9), ("５０％", chinese, 50),
            (" % 62 ", english, 62), ("٥٨٪", arabic, 58), ("६३", english, 63),
            ("9８", chinese, 98), ("42\u{202F}%", french, 42), ("\u{1D7DC}", english, 4)
        ]
        for (text, locale, expected) in accepted {
            try require(parseVolumePercent(text, locale: locale) == expected, "Expected a decimal percentage from \(text).")
        }

        let rejected = [
            "", " ", "%", "101", "1000000000000000000000000", "-12", "−12", "+15", "12.0", "12,0",
            "1,000", "1 00", "1\u{202F}00", "1e2", "0x22", "50%%", "%50٪", "50‰",
            "prefix 30", "2\n0", "50%\nvideo", "²", "Ⅳ", "½", "4️⃣", "4\u{200B}2"
        ]
        for text in rejected {
            try require(parseVolumePercent(text, locale: english) == nil, "Invalid input must not parse: \(text).")
        }
        print("PASS: strict localized percentage parsing and invalid pasted input")
    }

    private static func checkProcessOutputActivity() throws {
        let now = ContinuousClock.now
        let grouped = AudioApp(id: "test.group", name: "Browser", url: nil, processes: [1, 2],
                               active: true, sourceDevices: [])
        let inputOnly = AudioApp(id: "test.input", name: "Input", url: nil, processes: [3],
                                 active: false, sourceDevices: [])
        let unknown = AudioApp(id: "test.unresolved.4", name: "Unknown owner", url: nil, processes: [4],
                               active: true, sourceDevices: [])
        let idle = AudioApp(id: "test.pinned", name: "Offline favorite", url: nil, processes: [],
                            active: false, sourceDevices: [])
        try require(ProcessOutputActivity(apps: [inputOnly, unknown, idle], observedAt: now) == nil,
                    "An input-only client, unresolved owner and offline pin provide no output evidence.")
        let observed = ProcessOutputActivity(apps: [grouped, inputOnly, unknown, idle], observedAt: now)
        try require(observed?.currentAppIDs(at: now) == [grouped.id],
                    "Several processes attributed to one active app produce one badge, even without a known device.")
        try require(observed?.currentAppIDs(at: now.advanced(by: .milliseconds(2999))) == [grouped.id]
                    && observed?.currentAppIDs(at: now.advanced(by: .seconds(3))).isEmpty == true,
                    "A scan expires at its deadline without requiring another controller response.")

        let renewed = ProcessOutputActivity(apps: [grouped], observedAt: now.advanced(by: .seconds(2)))!
        try require(!renewed.refreshesBadges(after: observed, at: renewed.observedAt)
                    && renewed.currentAppIDs(at: now.advanced(by: .seconds(4))) == [grouped.id],
                    "Renewal must extend the badge lifetime without a redraw.")
        try require(renewed.refreshesBadges(after: observed, at: now.advanced(by: .seconds(3)))
                    && renewed.refreshesBadges(after: nil, at: renewed.observedAt),
                    "First activity and renewed activity after expiry must redraw.")

        var feed = ProcessOutputActivityFeed(startedAt: now)
        feed.accept(observed, sequence: 1)
        try require(feed.latest == observed, "A positive scan is visible without an applied routing revision.")
        feed.accept(nil, sequence: 3)
        feed.accept(observed, sequence: 2)
        try require(feed.latest == nil, "A scan failure clears evidence and a delayed success cannot resurrect it.")
        feed.setSleeping(true, at: now.advanced(by: .seconds(1)))
        feed.accept(observed, sequence: 4)
        try require(feed.latest == nil, "Sleep suppresses delayed positive evidence.")
        let wake = now.advanced(by: .seconds(2))
        feed.setSleeping(false, at: wake)
        feed.accept(observed, sequence: 5)
        try require(feed.latest == nil, "Wake rejects observations gathered before waking.")
        let afterWake = ProcessOutputActivity(apps: [grouped], observedAt: wake)
        feed.accept(afterWake, sequence: 6)
        try require(feed.latest == afterWake, "A fresh output scan can restore the stream badge after waking.")
        print("PASS: source output evidence grouping, expiration, unknown scan, ordering and sleep/wake")
    }

    private static func checkAudioChangeHistory() throws {
        let a = AudioApp(id: "test.volume.a", name: "A", url: nil, processes: [], active: false, sourceDevices: [])
        let b = AudioApp(id: "test.volume.b", name: "B", url: nil, processes: [], active: false, sourceDevices: [])
        let start = Preference(volume: 60, name: a.name)
        let destination = AudioUndoDestination(preference: start, inventoryIsCurrent: true, devices: [speaker], defaultID: speaker.id)
        var history = AudioChangeHistory()
        history.recordMute(for: b, before: false, destination: destination)
        let previous = history.entry
        let token = history.beginVolumeGesture(for: a, volume: start.volume, destination: destination)
        try require(!history.recordVolume(for: a, before: 60, after: 60, destination: destination, gesture: token)
                    && history.entry == previous, "A no-op before a gesture preserves the previous action.")
        try require(history.recordVolume(for: a, before: 60, after: 70, destination: destination, gesture: token),
                    "First volume change is accepted.")
        try require(history.recordVolume(for: a, before: 70, after: 85, destination: destination, gesture: token)
                    && history.entry?.change == .volume(before: 60, after: 85), "A gesture keeps its original value.")
        try require(!history.recordVolume(for: b, before: 50, after: 77, destination: destination, gesture: token)
                    && history.entry?.appID == a.id, "A token cannot write another application.")
        try require(history.recordVolume(for: a, before: 85, after: 60, destination: destination, gesture: token)
                    && history.entry == previous, "Returning a gesture to its initial value restores prior undo.")
        history.endVolumeGesture(token)
        try require(!history.recordVolume(for: a, before: 60, after: 75, destination: destination, gesture: token),
                    "A completed gesture's late update cannot become a standalone action.")

        let held = history.beginVolumeGesture(for: a, volume: 60, destination: destination)
        try require(history.recordVolume(for: a, before: 60, after: 65, destination: destination, gesture: held),
                    "A subsequent gesture starts independently.")
        try require(history.recordVolume(for: b, before: 100, after: 99, destination: destination, gesture: nil)
                    && history.entry?.appID == b.id, "A discrete step replaces the preceding action.")
        try require(!history.recordVolume(for: a, before: 65, after: 70, destination: destination, gesture: held),
                    "A stale held key cannot overwrite a newer action on another app.")
        let newer = history.beginVolumeGesture(for: a, volume: 65, destination: destination)
        history.endVolumeGesture(held)
        try require(history.recordVolume(for: a, before: 65, after: 70, destination: destination, gesture: newer),
                    "Ending an older sequence must not close the new sequence.")

        let saved = Preference(volume: 70, name: a.name)
        var edited = saved
        edited.outputUID = headset.uid
        edited.outputName = headset.name
        history.invalidateEdit(for: a.id, before: saved, after: edited)
        try require(history.entry?.change == .volume(before: 65, after: 70),
                    "Changing route is not an undo step and keeps the recorded field.")
        try require(!history.recordVolume(for: a, before: 70, after: 80, destination: destination, gesture: newer),
                    "Changing the target ends an in-progress gesture.")
        edited.muted = true
        history.invalidateEdit(for: a.id, before: saved, after: edited)
        try require(history.entry?.appID == a.id, "Changing an unrecorded field must not erase volume undo.")
        let beforeReset = edited
        edited.resetVolume()
        history.invalidateEdit(for: a.id, before: beforeReset, after: edited)
        try require(history.entry == nil, "A reset of the recorded field invalidates history without adding a new step.")
        print("PASS: single-step gesture history, net no-op, separate apps and stale token rejection")
    }

    private static func checkUndoOutputSafety() throws {
        let app = AudioApp(id: "test.volume", name: "Test Source", url: nil, processes: [81], active: true,
                           sourceDevices: [speaker.id])
        let devices = [speaker, headset]
        let follow = Preference(volume: 50, name: app.name)

        func output(_ preference: Preference, devices listed: [OutputDevice] = devices, defaultID: AudioObjectID = speaker.id,
                    current: Bool = true, known: Bool? = nil, enabled: Bool = false, online: Bool = true) -> AudioUndoOutputContext {
            AudioUndoOutputContext(preference: preference, inventoryIsKnown: known ?? current,
                                   inventoryIsCurrent: current, devices: listed,
                                   defaultID: defaultID, processingEnabled: enabled, sourceOnline: online)
        }

        func volumeUndo(from oldVolume: Double, to newVolume: Double, original: AudioUndoOutputContext) -> AudioUndoEntry {
            AudioUndoEntry(appID: app.id, appName: app.name, change: .volume(before: oldVolume, after: newVolume),
                           destination: original.destination)
        }

        let raise = volumeUndo(from: 75, to: 50, original: output(follow))
        try require(raise.restoredPreference(follow, output: output(follow))?.volume == 75,
                    "A confirmed unchanged default can restore gain.")
        try require(raise.restoredPreference(follow, output: output(follow, defaultID: headset.id)) == nil,
                    "A confirmed default change blocks restoring gain.")
        try require(raise.restoredPreference(follow, output: output(follow, current: false)) == nil,
                    "An unapplied routing revision or unknown inventory cannot confirm the current default.")
        try require(raise.restoredPreference(follow, output: output(follow, current: false, enabled: true, online: false)) == nil,
                    "Unknown default stays blocked when processing is on even for an offline application.")
        try require(raise.restoredPreference(follow, output: output(follow, current: false, enabled: false)) == nil,
                    "Unknown default stays blocked for a live app even when processing is off.")
        try require(raise.restoredPreference(follow, output: output(follow, current: false, enabled: false, online: false))?.volume == 75,
                    "No live source and processing off can save a following-system adjustment with unknown inventory.")
        try require(raise.restoredPreference(follow, output: output(follow, defaultID: headset.id, enabled: false, online: false)) == nil,
                    "Known default changes remain blocked even offline.")
        try require(raise.restoredPreference(follow, output: output(follow, defaultID: headset.id, current: false,
                                                                   known: true, online: false)) == nil,
                    "A pending preference revision must not erase an already observed default change.")
        let unknownOriginal = volumeUndo(from: 75, to: 50, original: output(follow, current: false))
        try require(unknownOriginal.restoredPreference(follow, output: output(follow)) == nil,
                    "A live gain increase cannot compare against an unknown original default.")

        let release = volumeUndo(from: 100, to: 50, original: output(follow))
        try require(raise.restoredPreference(follow, output: output(follow, enabled: true)) == nil,
                    "While processing, even a confirmed unchanged default can race the next audio-owner request.")
        try require(raise.restoredPreference(follow, output: output(follow, enabled: true, online: false)) == nil,
                    "A following-system gain increase is unavailable during processing even if the source is offline.")
        try require(release.restoredPreference(follow, output: output(follow, enabled: true)) == nil,
                    "Undo must not release a live tap and restore full native gain while following the system.")
        try require(release.restoredPreference(follow, output: output(follow))?.customized == false,
                    "After pausing processing, an unchanged default permits saving the original full volume.")

        var mutedFollow = follow
        mutedFollow.muted = true
        let undoUnmute = AudioUndoEntry(appID: app.id, appName: app.name, change: .mute(before: true, after: false),
                                        destination: output(follow).destination)
        try require(undoUnmute.restoredPreference(follow, output: output(follow, current: false, enabled: true)) == mutedFollow,
                    "Undo can restore mute during processing without confirming the output.")

        var explicit = follow
        explicit.outputUID = headset.uid
        explicit.outputName = "Remembered Headphones"
        let explicitRaise = volumeUndo(from: 100, to: 50, original: output(explicit))
        let restored = explicitRaise.restoredPreference(explicit, output: output(explicit, defaultID: speaker.id, enabled: true))
        try require(restored?.volume == 100 && restored?.outputUID == headset.uid && restored?.outputName == explicit.outputName,
                    "Undo keeps the explicit destination and its label, regardless of the system default.")
        try require(explicitRaise.restoredPreference(explicit, output: output(explicit, devices: [speaker])) == nil,
                    "A missing explicit device never permits a gain increase.")
        try require(explicitRaise.restoredPreference(explicit, output: output(explicit, current: false, enabled: false, online: false)) == nil,
                    "An explicit target still requires confirmation with processing off and the app offline.")
        let duplex = OutputDevice(id: headset.id, uid: headset.uid, name: headset.name, profile: .inputStreams)
        try require(raise.restoredPreference(follow, output: output(follow, devices: [speaker, duplex],
                                                                   defaultID: duplex.id, online: false)) == nil,
                    "A known system default change still blocks undo when the new default is unsupported.")
        try require(explicitRaise.restoredPreference(explicit, output: output(explicit, devices: [speaker, duplex])) == nil,
                    "A visible but unsupported explicit device cannot confirm the destination.")
        try require(raise.restoredPreference(explicit, output: output(explicit)) == nil,
                    "A gain increase cannot move to a newly selected output.")

        var muted = explicit
        muted.muted = true
        let muteUndo = AudioUndoEntry(appID: app.id, appName: app.name, change: .mute(before: false, after: true),
                                      destination: output(explicit).destination)
        var volumeChangedWhileMuted = muted
        volumeChangedWhileMuted.volume = 61
        let unmuted = muteUndo.restoredPreference(volumeChangedWhileMuted, output: output(volumeChangedWhileMuted))
        try require(unmuted?.muted == false && unmuted?.volume == 61 && unmuted?.outputUID == headset.uid,
                    "Undo mute restores only mute even after a separate volume edit.")
        try require(muteUndo.restoredPreference(muted, output: output(muted, devices: [speaker])) == nil,
                    "Undo unmute cannot increase gain when the explicit target is missing.")
        try require(explicitRaise.restoredPreference(muted, output: output(muted, current: false))?.muted == true,
                    "Restoring volume under mute cannot increase audible gain and leaves mute set.")
        let lower = volumeUndo(from: 25, to: 50, original: output(follow))
        try require(lower.restoredPreference(explicit, output: output(explicit, current: false, enabled: true))?.volume == 25,
                    "Reducing saved gain is safe even when the output changed and its inventory is unknown.")
        var movedVolume = explicit
        movedVolume.volume = 49
        try require(explicitRaise.restoredPreference(movedVolume, output: output(movedVolume)) == nil,
                    "Undo must not overwrite a field that no longer matches its recorded after value.")
        print("PASS: route-aware undo protects known, missing, pending, and native output transitions")
    }

    private static func checkVolumeSceneStorage() throws {
        let a = VolumeSceneApp(id: "local.tests.scene.a", name: "Same", volume: 20, muted: false)
        let b = VolumeSceneApp(id: "local.tests.scene.b", name: "Same", volume: 42, muted: true)
        let invalid = VolumeSceneApp(id: "local.tests.scene.invalid", name: "Invalid", volume: 101, muted: false)
        let list = SceneAppList(candidates: [b, a], primaryIDs: [a.id, "offline"])
        try require(list.rows(expanded: false, selected: [], query: "") == [a],
                    "Only eligible primary apps appear initially.")
        try require(list.rows(expanded: true, selected: [], query: " SaME ") == [a, b]
                    && list.rows(expanded: true, selected: [], query: "SCENE.B") == [b],
                    "Search matches names and distinguishes identical names by ID.")
        try require(list.rows(expanded: true, selected: [b.id], query: "missing").isEmpty
                    && list.rows(expanded: false, selected: [b.id, "offline"], query: "missing") == [a, b],
                    "Folding restores checked available rows even after an empty search.")
        let candidates = [a, b, invalid]
        guard let first = VolumeScene.create(name: "  Work  day  ", appIDs: [b.id], candidates: candidates, existing: []) else {
            throw CheckFailure(description: "Could not create a scene with one selected application.")
        }
        try require(first.name == "Work  day" && first.apps == [b], "Scene keeps the display name and only captures a checked ID.")
        try require(VolumeScene.create(name: " work day ", appIDs: [a.id], candidates: candidates, existing: [first]) == nil,
                    "Case and spacing do not create visually duplicate names.")
        try require(VolumeScene.create(name: " ", appIDs: [a.id], candidates: candidates, existing: []) == nil
                    && VolumeScene.create(name: "Unused", appIDs: [], candidates: candidates, existing: []) == nil,
                    "A scene needs a visible name and an explicit selection.")
        try require(VolumeScene.create(name: "Missing", appIDs: [b.id, "local.tests.missing"], candidates: candidates, existing: []) == nil
                    && VolumeScene.create(name: "Invalid", appIDs: [a.id, invalid.id], candidates: candidates, existing: []) == nil,
                    "Missing or invalid selections must not save a partial scene.")
        let other = VolumeScene(id: UUID(), name: "Other", apps: [a, a, b, invalid])
        let invalidScene = VolumeScene(id: UUID(), name: "Invalid only", apps: [invalid])
        let latinI = VolumeScene(id: UUID(), name: "I", apps: [a])
        let dotless = VolumeScene(id: UUID(), name: "ı", apps: [b])
        try require(VolumeScene.normalized([latinI, dotless]) == [latinI, dotless],
                    "Stable folding does not collapse I and dotless i under the current system locale.")
        let normalized = VolumeScene.normalized([first, first, invalidScene, other, latinI, dotless])
        try require(normalized.map(\.id) == [first.id, other.id, latinI.id] && normalized[1].apps == [a, b],
                    "Reload drops invalid rows and duplicates before enforcing the three-scene cap.")
        try require(VolumeScene.create(name: "Fourth", appIDs: [a.id], candidates: candidates, existing: normalized) == nil,
                    "Do not evict an existing scene to save a fourth.")

        let data = try JSONEncoder().encode(normalized)
        let decoded = try JSONDecoder().decode([VolumeScene].self, from: data)
        try require(VolumeScene.normalized(decoded) == normalized, "Scene storage round-trips across reload.")
        let records = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        let keys = records?.first.map { Set($0.keys) }
        let rowKeys = (records?.first?["apps"] as? [[String: Any]])?.first.map { Set($0.keys) }
        try require(keys == ["id", "name", "apps"] && rowKeys == ["id", "name", "volume", "muted"],
                    "Saved JSON contains only scene identity and selected app volume and mute, without output or process evidence.")
        print("PASS: scene schema, selected apps, name normalization, limit, and storage reload")
    }

    private static func checkSceneExecutionIdentity() throws {
        let id = "local.tests.actor-source"
        let app = AudioApp(id: id, name: "Actor source", url: nil, processes: [21, 18], active: true, sourceDevices: [])
        let restarted = AudioApp(id: id, name: app.name, url: nil, processes: [91], active: true, sourceDevices: [])
        let preference = Preference(volume: 65, outputUID: headset.uid, name: app.name)
        let evidence = VolumeSceneRoute(processes: [18, 21], selectedOutputUID: headset.uid,
                                        outputID: headset.id, outputUID: headset.uid)
        try require(evidence.matches(app: app, preference: preference, output: headset),
                    "The owner can accept the same process set and output.")
        try require(!evidence.matches(app: restarted, preference: preference, output: headset),
                    "A late replacement process must not inherit the rendered scene transaction.")
        try require(!evidence.matches(app: app, preference: preference, output: speaker),
                    "The owner cannot replace the confirmed output with the speaker.")
        var followSystem = preference
        followSystem.outputUID = nil
        try require(!evidence.matches(app: app, preference: followSystem, output: headset),
                    "A newer output selection invalidates the proposed scene.")
    }

    private static func checkVolumeScenePreviewAndUndo() throws {
        func saving(_ id: String, _ volume: Double, muted: Bool = false) -> VolumeSceneApp {
            VolumeSceneApp(id: "local.tests.scene." + id, name: "Same", volume: volume, muted: muted)
        }

        func source(_ saved: VolumeSceneApp, _ volume: Double, muted: Bool = false, device: OutputDevice? = headset,
                    explicit: Bool = true, process: AudioObjectID? = 80, active: Bool = true) -> VolumeSceneSource {
            let app = AudioApp(id: saved.id, name: saved.name, url: nil, processes: process.map { [$0] } ?? [],
                               active: active, sourceDevices: [])
            let preference = Preference(volume: volume, muted: muted, outputUID: explicit ? device?.uid : nil,
                                        name: "Stored name", appPath: "/Applications/Local.app", outputName: device?.name)
            let route = device.map {
                VolumeSceneRoute(processes: app.processes.sorted(), selectedOutputUID: preference.outputUID,
                                 outputID: $0.id, outputUID: $0.uid)
            }
            return VolumeSceneSource(app: app, preference: preference, route: route)
        }

        func output(_ preference: Preference, enabled: Bool, defaultID: AudioObjectID = headset.id) -> AudioUndoOutputContext {
            AudioUndoOutputContext(preference: preference, inventoryIsKnown: true, inventoryIsCurrent: true,
                                   devices: [speaker, headset], defaultID: defaultID, processingEnabled: enabled, sourceOnline: true)
        }

        let lower = saving("lower", 25)
        let mute = saving("mute", 70, muted: true)
        let offline = saving("offline", 10)
        let unknown = saving("unknown", 25)
        let raised = saving("raised", 50, muted: true)
        let unmuted = saving("unmuted", 25)
        let equal = saving("equal", 30)
        let paused = saving("paused", 12)
        let needsTakeover = saving("default", 18)
        let scene = VolumeScene(id: UUID(), name: "Test", apps: [lower, mute, offline, unknown, raised, unmuted, equal, paused, needsTakeover])
        let before = [
            lower.id: source(lower, 60), mute.id: source(mute, 70), offline.id: source(offline, 100, process: nil),
            unknown.id: source(unknown, 80, device: nil), raised.id: source(raised, 45, muted: true),
            unmuted.id: source(unmuted, 40, muted: true), equal.id: source(equal, 30),
            paused.id: source(paused, 90, active: false), needsTakeover.id: source(needsTakeover, 100, explicit: false)
        ]
        let preview = makeVolumeScenePreview(scene, sources: before)
        try require(preview.changes.map(\.id) == [lower.id, mute.id], "Only confirmed non-increasing changes appear, by Bundle ID.")
        let preferences = before.mapValues { $0.preference }
        let replacements = preview.replacements(in: preferences)
        try require(replacements?.count == 2 && replacements?[lower.id]?.volume == 25 &&
                    replacements?[mute.id]?.muted == true && replacements?[lower.id]?.outputUID == headset.uid,
                    "Scene changes preserve the selected output and skip unconfirmed rows.")
        var stale = preferences
        stale[mute.id]?.volume = 69
        try require(preview.replacements(in: stale) == nil, "A stale row rejects the whole batch.")
        stale = preferences
        stale[lower.id]?.outputUID = nil
        try require(preview.replacements(in: stale) == nil, "Changing output invalidates a scene batch.")
        let row = before[lower.id]!
        for verified in [false, true] {
            let observed = VolumeSceneSource.observed(row.app, preference: row.preference, canVerify: verified,
                                                      devices: [speaker, headset], defaultID: speaker.id)
            try require(observed.route == (verified ? row.route : nil), "Only verified routes provide scene evidence.")
        }
        let skips = Dictionary(uniqueKeysWithValues: preview.skips.map { ($0.id, $0.reason) })
        try require(skips == [offline.id: .offline, unknown.id: .unconfirmed, raised.id: .wouldIncrease,
                              unmuted.id: .wouldIncrease, paused.id: .unconfirmed, needsTakeover.id: .unconfirmed],
                    "Preview omits equal rows, skips offline and unconfirmed rows, and forbids higher stored volume or unmuting.")
        try require(makeVolumeScenePreview(scene, sources: before) == preview, "Unchanged evidence remains valid across snapshot polls.")
        var changed = before
        changed[lower.id] = source(lower, 61)
        try require(makeVolumeScenePreview(scene, sources: changed) != preview, "A new current volume invalidates a preview.")
        changed[lower.id] = source(lower, 60, process: 88)
        try require(makeVolumeScenePreview(scene, sources: changed) != preview, "A replacement process invalidates a preview.")
        changed[lower.id] = source(lower, 60, device: speaker)
        try require(makeVolumeScenePreview(scene, sources: changed) != preview, "A changed output invalidates a preview even with equal visible settings.")

        let undo = VolumeSceneUndo(preview)
        var after = [
            lower.id: source(lower, 25, muted: true),
            mute.id: source(mute, 51, muted: true)
        ]
        guard let restored = undo.restoringPreferences(from: after, outputContext: { output($0, enabled: true) }) else {
            throw CheckFailure(description: "Could not undo both on the original explicit output.")
        }
        try require(restored[lower.id]?.volume == 60 && restored[lower.id]?.muted == true
                    && restored[mute.id]?.volume == 51 && restored[mute.id]?.muted == false,
                    "Each row restores only the fields its scene changed.")
        try require(restored[mute.id]?.outputUID == headset.uid && restored[mute.id]?.outputName == headset.name
                    && restored[mute.id]?.appPath == "/Applications/Local.app" && restored.count == 2,
                    "The batch writes no skipped row and preserves route and app metadata.")
        after[mute.id] = source(mute, 51, muted: false)
        try require(undo.restoringPreferences(from: after, outputContext: { output($0, enabled: true) }) == nil,
                    "A single touched field mismatch rejects the whole undo.")
        after[mute.id] = source(mute, 51, muted: true, process: nil)
        try require(undo.restoringPreferences(from: after, outputContext: { output($0, enabled: true) }) == nil,
                    "An offline row blocks all restoration.")
        after[mute.id] = source(mute, 51, muted: true, process: 81)
        try require(undo.restoringPreferences(from: after, outputContext: { output($0, enabled: true) }) == nil,
                    "A new helper process blocks all restoration.")
        after[mute.id] = source(mute, 51, muted: true, device: speaker)
        try require(undo.restoringPreferences(from: after, outputContext: { output($0, enabled: true) }) == nil,
                    "Moving one app to a different output blocks all restoration.")

        let followingScene = VolumeScene(id: UUID(), name: "Following", apps: [lower])
        let followingBefore = source(lower, 60, explicit: false)
        let following = VolumeSceneUndo(makeVolumeScenePreview(followingScene, sources: [lower.id: followingBefore]))
        let followingAfter = source(lower, 25, explicit: false)
        try require(following.restoringPreferences(from: [lower.id: followingAfter],
                                                   outputContext: { output($0, enabled: true) }) == nil,
                    "Never raise gain via a following-system route while processing.")
        let pausedAfter = source(lower, 25, explicit: false, active: false)
        try require(following.restoringPreferences(from: [lower.id: pausedAfter],
                                                   outputContext: { output($0, enabled: false) })?[lower.id]?.volume == 60,
                    "Paused processing can save an undo after verifying the same live process and destination.")
        try require(following.restoringPreferences(from: [lower.id: pausedAfter],
                                                   outputContext: { output($0, enabled: false, defaultID: speaker.id) }) == nil,
                    "Gain safety still compares the original output evidence after pausing.")

        var history = AudioChangeHistory()
        let destination = output(followingBefore.preference, enabled: true).destination
        let oldToken = history.beginVolumeGesture(for: followingBefore.app, volume: 60, destination: destination)
        history.recordScene(following)
        try require(!history.recordVolume(for: followingBefore.app, before: 25, after: 35, destination: destination, gesture: oldToken)
                    && history.step == .scene(following), "Applying a scene retires prior gesture tokens.")
        let newToken = history.beginVolumeGesture(for: followingBefore.app, volume: 25, destination: destination)
        try require(history.recordVolume(for: followingBefore.app, before: 25, after: 35, destination: destination, gesture: newToken)
                    && history.entry != nil, "A real new volume change replaces scene undo.")
        try require(history.recordVolume(for: followingBefore.app, before: 35, after: 25, destination: destination, gesture: newToken)
                    && history.step == .scene(following), "A net no-op gesture restores scene history.")
        history.recordMute(for: followingBefore.app, before: false, destination: destination)
        try require(history.entry?.change == .mute(before: false, after: true), "A later real mute action replaces the batch.")
        print("PASS: scene eligibility, stale previews, field-only atomic preference undo, and gesture precedence")
    }

    private static func checkIssuePresentation() throws {
        let failure = RouteNotice("No frames after recovery", display: .failure(revision: 8, selectedOutputUID: "headset", evidence: .confirmedRoute))
        let uncertain = RouteNotice("Could not start", display: .failure(revision: 8, selectedOutputUID: "headset", evidence: .authorizationUnverified))
        let transition = RouteNotice("Switching", display: .transition)
        let waiting = RouteNotice("Waiting to start", display: .waitingForApp)

        func issue(_ notice: RouteNotice? = nil, unavailable: Bool = false,
                   rendering: Bool = false, blocked: Bool = false) -> MixerRowIssue? {
            classifyMixerRowIssue(outputUnavailable: unavailable, currentNotice: notice,
                                  rendering: rendering, globallyBlocked: blocked)
        }

        try require(issue() == nil && issue(waiting) == nil, "normal and waiting rows stay quiet")
        try require(issue(transition, unavailable: true) == nil, "switching wins over a transient unavailable selection")
        try require(!confirmedOutputUnavailable(uid: "headset", inventoryKnown: false, containsUID: false),
                    "a failed enumeration cannot confirm an unavailable device")
        let unavailable = confirmedOutputUnavailable(uid: "headset", inventoryKnown: true, containsUID: false)
        try require(issue(unavailable: unavailable) == .outputUnavailable,
                    "explicit selection absent from the known selectable inventory is unavailable")
        try require(!confirmedOutputUnavailable(uid: nil, inventoryKnown: true, containsUID: false),
                    "following system has no explicit missing selection")
        try require(!confirmedOutputUnavailable(uid: "headset", inventoryKnown: true, containsUID: true),
                    "reappearance in the inventory clears the unavailability indicator")
        let current = currentRouteNotice(failure, revision: 8, appliedRevision: 8)
        try require(issue(current) == .routingFailed(detail: failure.message), "confirmed current failure is actionable")
        try require(issue(currentRouteNotice(failure, revision: 9, appliedRevision: 8)) == nil,
                    "a newer pending intent invalidates the old failure")
        try require(issue(currentRouteNotice(failure, revision: 9, appliedRevision: 9)) == nil,
                    "a carried-forward failure also remains invalid after a new snapshot")
        try require(issue(uncertain) == nil, "unverified authorization is not an individual confirmed route failure")
        let retained = retainedFailure(failure, sameAttempt: true, remainsFailed: true, revision: 9, selectedOutputUID: "headset")
        try require(issue(currentRouteNotice(retained, revision: 9, appliedRevision: 9)) == .routingFailed(detail: failure.message),
                    "another row or a gain edit can republish the failure of the same locked attempt")
        try require(retainedFailure(failure, sameAttempt: false, remainsFailed: true, revision: 9, selectedOutputUID: "headset") == nil,
                    "an output, process, or format change cannot carry forward old failure")
        try require(retainedFailure(failure, sameAttempt: true, remainsFailed: false, revision: 9, selectedOutputUID: "headset") == nil,
                    "retry or successful recovery clears locked evidence")
        try require(retainedFailure(uncertain, sameAttempt: true, remainsFailed: true,
                                    revision: 9, selectedOutputUID: "other missing headset") == nil,
                    "two different missing output UIDs can share one wait attempt but not its notice")
        try require(retainedFailure(uncertain, sameAttempt: true, remainsFailed: true,
                                    revision: 9, selectedOutputUID: nil) == nil,
                    "following system cannot inherit a failure for an explicit selection")
        let safety = RouteNotice("Original playback may continue", display: .safetyDetail)
        try require(currentRouteNotice(safety, revision: 9, appliedRevision: 8) == safety,
                    "a source-mute failure keeps its safety warning during the next request")
        try require(issue(safety, unavailable: true, blocked: true) == .safetyWarning(detail: safety.message),
                    "A cleanup safety warning takes precedence in the row slot, even during a global block.")
        let layoutFailure = RouteNotice("Unsupported tap buffer layout", display:
            .failure(revision: 8, selectedOutputUID: nil, evidence: .unspecified))
        try require(issue(layoutFailure) == .routingFailed(detail: layoutFailure.message),
                    "A layout failure without a separate authorization signal is actionable in the row.")
        let held = RouteNotice("Processing paused: error -2. Source mute requested.", display: layoutFailure.display,
                               safetyEvidence: .sourceMuteRequested)
        try require(issue(held, blocked: true) == .safetyWarning(detail: held.message),
                    "A current held source warning cannot be hidden by an unrelated global block.")
        let possibleNative = RouteNotice("Not applied: authorization unverified. Original playback may continue.",
                                         display: uncertain.display, safetyEvidence: .originalPlaybackMayContinue)
        try require(issue(possibleNative, blocked: true) == .safetyWarning(detail: possibleNative.message),
                    "A global permission notice must not hide the row's original playback warning.")
        let republishedHold = retainedFailure(held, sameAttempt: true, remainsFailed: true, revision: 9, selectedOutputUID: nil)
        try require(issue(currentRouteNotice(republishedHold, revision: 9, appliedRevision: 9)) ==
                    .safetyWarning(detail: held.message), "A still-held route preserves its warning through republication.")
        try require(issue(currentRouteNotice(held, revision: 9, appliedRevision: 8)) ==
                    .safetyWarning(detail: held.message), "An in-flight revision must retain the last confirmed source mute warning.")
        try require(issue(currentRouteNotice(possibleNative, revision: 9, appliedRevision: 8), blocked: true) ==
                    .safetyWarning(detail: possibleNative.message), "An in-flight revision must retain the possible native playback warning.")
        try require(issue(currentRouteNotice(held, revision: 10, appliedRevision: 9)) == nil,
                    "A warning unconfirmed in the last snapshot cannot reappear during a request.")
        try require(issue(currentRouteNotice(held, revision: 9, appliedRevision: 9)) == nil,
                    "Replacement snapshots must not present stale failure evidence.")
        try require(issue(RouteNotice("Saved", display: .processingOff)) == nil,
                    "A normal processing-off state must not show an exception badge.")
        try require(issue(current, unavailable: true, blocked: true) == nil,
                    "a global block takes precedence over row issues")
        try require(issue(current, rendering: true) == nil, "observed rendering clears the badge")
        try require(classifyMixerPermissionNotice(appDeclined: true, systemUnverified: false, globalError: false,
                                                 presentingConsent: false) == .appDeclined,
                    "declining in MixGlide is a distinct signal")
        try require(classifyMixerPermissionNotice(appDeclined: false, systemUnverified: true, globalError: false,
                                                 presentingConsent: false) == .systemUnverified,
                    "start error has unknown system authorization")
        try require(classifyMixerPermissionNotice(appDeclined: true, systemUnverified: true, globalError: false,
                                                 presentingConsent: true) == nil,
                    "the global notice stays quiet while the existing modal presents consent")
        try require(classifyMixerPermissionNotice(appDeclined: false, systemUnverified: true, globalError: true,
                                                 presentingConsent: false) == nil,
                    "global error occupies the single global status position")
        print("PASS: row issue evidence, stale requests, global precedence, and recovery")
    }

    private static func checkSupersededPreparation() throws {
        let intent = RouteRevision()
        let a = intent.advance()
        var events: [String] = []
        try require(intent.finishPreparation(a, activate: { events.append("activate A") },
                                             discard: { events.append("discard A") }), "A starts")
        let b = intent.advance()
        var pending = PendingRouteWork()
        pending.enqueue(scan: true, retry: .all)
        let c = intent.advance()  // Arrives while fake B is still inside HAL start.
        pending.enqueue(scan: false, retry: .none)
        let work = pending.take()
        try require(work?.scan == true && work?.retry == .all && pending.take() == nil, "coalescing keeps scan and retry")
        let acceptedB = intent.finishPreparation(b, activate: { events.append("activate B") },
                                                   discard: { events.append("discard B output") })
        do {
            _ = try intent.finishPreparation(b, activate: { events.append("activate failed B") },
                                             discard: { throw CheckFailure(description: "simulated unregister failure") })
            throw CheckFailure(description: "discard must surface a cleanup failure")
        } catch let error as CheckFailure {
            try require(error.description == "simulated unregister failure", "superseded cleanup errors reach the owner")
        }
        try require(!acceptedB, "B cannot open gain or report completion")
        try require(!intent.commit(b, { events.append("restart B") }), "stale recovery cannot reopen B")
        try require(intent.finishPreparation(c, activate: { events.append("activate C") },
                                             discard: { events.append("discard C") }), "C starts")
        try require(events == ["activate A", "discard B output", "activate C"], "only current preparations activate")
    }

    private static func checkUnresolvedTapRetention() throws {
        let preset = Preference(outputUID: headset.uid, name: "Test Source")
        try require(decideRoute(preset, devices: [speaker], defaultID: speaker.id) == .wait, "missing output waits")
        let following = Preference(volume: 40, name: "Test Source")
        try require(retainUnresolvedTap(enabled: true, preference: following, tracked: [7], live: [7]), "attenuated follow retains a live source")
        try require(!retainUnresolvedTap(enabled: true, preference: Preference(name: "Test Source"), tracked: [7], live: [7]), "reset releases a live source")
        try require(retainUnresolvedTap(enabled: true, preference: preset, tracked: [7], live: nil), "failed inventory retains source")
        try require(retainUnresolvedTap(enabled: true, preference: preset, tracked: [7], live: [7]), "unclassified live process retains source")
        try require(!retainUnresolvedTap(enabled: true, preference: preset, tracked: [7], live: [8]), "confirmed exit releases source")
        try require(!retainUnresolvedTap(enabled: false, preference: preset, tracked: [7], live: [7]), "user pause releases source")
    }

    private static func checkOutputFence() throws {
        let state = AMCreate(48000, 0)!
        defer { AMDestroy(state) }
        var input = [Float](repeating: 1, count: 1024)
        var output = [Float](repeating: 0, count: 1024)
        input.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                var source = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: inBytes.baseAddress))
                var target = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: outBytes.baseAddress))
                AMSetGain(state, 1)
                _ = AMIOProc(0,nil,&source,nil,&target,nil,UnsafeMutableRawPointer(state))
                AMFenceOutput(state)
                AMSetGain(state, 1) // Even a late gain update cannot revive a fenced callback.
                _ = AMIOProc(0,nil,&source,nil,&target,nil,UnsafeMutableRawPointer(state))
            }
        }
        try require(output.allSatisfy { $0 == 0 } && AMRenderedFrames(state) == 512, "fenced callbacks write only zero; they cannot report new rendered frames")
    }

    private enum HoldFailure: Error, Equatable { case mute, stop }

    private static func checkHoldCleanupAfterMuteFailure() throws {
        for stopFails in [false, true] {
            var events: [String] = []
            do {
                try holdRoute(fence: { events.append("fence") }, muteSource: {
                    events.append("mute")
                    throw HoldFailure.mute
                }, stopOutput: {
                    events.append("stop")
                    if stopFails { throw HoldFailure.stop }
                })
                throw CheckFailure(description: "hold must report failure")
            } catch let error as HoldFailure {
                try require(error == (stopFails ? .stop : .mute), "cleanup failure must take priority")
            }
            try require(events == ["fence", "mute", "stop"], "stop even when source mute failed")
        }
        print("PASS: output teardown attempted after source mute failure; cleanup error retains priority")
    }

    private static func checkDisconnectionPreference() throws {
        let old = Data(#"{"name":"Probe","volume":41,"muted":true,"outputUID":"headset"}"#.utf8)
        var choice = try JSONDecoder().decode(Preference.self, from: old)
        try require(choice.outputName == nil && choice.volume == 41 && choice.muted, "old preferences still decode")
        choice.outputName = "A long remembered headset name"
        let saved = try JSONDecoder().decode(Preference.self, from: JSONEncoder().encode(choice))
        try require(saved.outputName == choice.outputName && saved.outputUID == headset.uid, "remember label and UID")
        let duplex = OutputDevice(id: headset.id, uid: headset.uid, name: headset.name, profile: .inputStreams)
        try require(decideRoute(saved, devices: [speaker, duplex], defaultID: speaker.id) == .wait, "changed profile cannot fall back")
        try require(decideRoute(Preference(name: "Probe"), devices: [speaker, duplex], defaultID: duplex.id) == .wait, "unsupported system device waits")
        let reconnected = OutputDevice(id: 30, uid: headset.uid, name: "New headset label")
        try require(decideRoute(saved, devices: [speaker, reconnected], defaultID: speaker.id) == .explicit(30), "reconnect resolves UID, never label")
        print("PASS: legacy preference, remembered output name, no duplex fallback, reconnect by UID")
    }

    private static func checkExplicitOutput() throws {
        let preset = Preference(outputUID: headset.uid, name: "Test Source")
        try require(
            decideRoute(preset, devices: [speaker, headset], defaultID: speaker.id) == .explicit(headset.id),
            "A configured UID must override the default even when the default is available."
        )
        try require(
            decideRoute(preset, devices: [speaker], defaultID: speaker.id) == .wait,
            "A missing explicit headset must never select the default speaker."
        )
        let misleadingName = OutputDevice(id: 21, uid: "replacement", name: headset.name)
        try require(
            decideRoute(preset, devices: [speaker, headset, misleadingName], defaultID: misleadingName.id) == .explicit(headset.id),
            "An available explicit output must stay selected when the system default changes."
        )
        try require(
            decideRoute(preset, devices: [speaker, misleadingName], defaultID: speaker.id) == .wait,
            "A duplicate display name must never match the saved UID."
        )
        let reconnected = OutputDevice(id: 22, uid: headset.uid, name: "Renamed Headphones")
        try require(
            decideRoute(preset, devices: [speaker, reconnected], defaultID: speaker.id) == .explicit(reconnected.id),
            "A reconnected headset must resolve by UID even when its object ID and name change."
        )
    }

    private static func checkSystemOutput() throws {
        let preset = Preference(volume: 40, name: "Test Source")
        try require(
            decideRoute(preset, devices: [speaker, headset], defaultID: speaker.id) == .follow(speaker.id),
            "An app that follows the system must use the available default."
        )
        try require(
            decideRoute(preset, devices: [speaker, headset], defaultID: headset.id) == .follow(headset.id),
            "An app that follows the system must change target when the default changes."
        )
        try require(
            decideRoute(preset, devices: [headset], defaultID: speaker.id) == .wait,
            "A missing or unsupported default must not select a different device."
        )

        var manualFallback = Preference(volume: 40, outputUID: headset.uid, name: "Test Source")
        try require(
            decideRoute(manualFallback, devices: [speaker, headset], defaultID: headset.id) == .explicit(headset.id)
                && decideRoute(manualFallback, devices: [speaker, headset], defaultID: speaker.id) == .explicit(headset.id)
                && manualFallback.outputUID == headset.uid,
            "Switching the OS default must never overwrite an explicitly assigned source."
        )
        manualFallback.outputUID = nil
        try require(
            decideRoute(manualFallback, devices: [speaker], defaultID: speaker.id) == .follow(speaker.id),
            "An explicit user change back to system output must allow the current default."
        )
    }

    private static func checkMuteAndReset() throws {
        let muted = Preference(volume: 37, muted: true, outputUID: headset.uid, name: "Test Source")
        let stored = try JSONEncoder().encode(muted)
        var restored = try JSONDecoder().decode(Preference.self, from: stored)
        try require(restored == muted, "A persisted preference must retain volume, mute and output UID.")
        try require(restored.gain == 0, "Mute must apply zero gain from the persisted preference.")
        restored.muted = false
        try require(restored.volume == 37 && abs(restored.gain - 0.37) < 0.000_001, "Unmute must restore the pre-mute gain.")

        restored.volume = 100
        try require(restored.customized, "An explicit output at full volume still requires routing.")
        restored.outputUID = nil
        try require(!restored.customized, "Full volume, unmuted, system output must clear the customization predicate.")
        restored.muted = true
        try require(restored.customized, "Mute alone must still require routing.")
        restored.muted = false
        restored.volume = 0
        try require(restored.customized && restored.gain == 0, "A zero-volume slider value must remain a customization.")
    }

    private static func checkApplicationOpening() throws {
        let id = "test.mixglide.player"
        let first = URL(fileURLWithPath: "/Applications/Player.app")
        let second = URL(fileURLWithPath: "/Applications/Another Player.app")
        let live = AudioApp(id: id, name: "Player", url: second, processes: [8], active: true, sourceDevices: [])
        let favorite = AudioApp(id: id, name: "Player", processes: [], active: false, sourceDevices: [])
        func target(_ app: AudioApp, pinned: Bool, running: [URL], installed: URL? = nil) -> URL? {
            MixerAppLauncher.target(for: app, pinned: pinned, running: running) { $0 == id ? installed : nil }
        }
        try require(target(live, pinned: false, running: [first, second]) == second, "Prefer the observed running copy")
        try require(target(favorite, pinned: true, running: [second], installed: first) == second,
                    "A silent favorite should reopen the running copy")
        try require(target(favorite, pinned: true, running: [], installed: first) == first,
                    "Look up an offline favorite by bundle identifier")
        try require(target(favorite, pinned: true, running: []) == nil &&
                    target(live, pinned: false, running: [], installed: first) == nil,
                    "Do not guess a missing target or restart a stale non-favorite")
        for blocked in ["com.apple.WebKit.unresolved.123", "com.aruistar.mixglide", "com.hd838a.RemoteMic"] {
            let app = AudioApp(id: blocked, name: "Player", processes: [], active: false, sourceDevices: [])
            try require(target(app, pinned: true, running: [first]) == nil, "Never open a protected or unresolved row")
        }
        print("PASS: running, silent, offline, missing and excluded app targets")
    }

    private static func checkSystemProcessVisibility() throws {
        let helper = URL(fileURLWithPath: "/System/Library/CoreServices/Example.app")
        try require(AppIdentityClassifier.isSystemHelper(helper, policy: .accessory)
                    && !AppIdentityClassifier.isSystemHelper(helper, policy: .regular)
                    && !AppIdentityClassifier.isSystemHelper(URL(fileURLWithPath: "/Applications/Menu.app"), policy: .accessory),
                    "Regular apps and third-party menu apps are not system helpers.")
        try require(AppIdentityClassifier.isSystemService(URL(fileURLWithPath: "/usr/libexec/example"))
                    && AppIdentityClassifier.isSystemService(URL(fileURLWithPath: "/usr/sbin/example"))
                    && !AppIdentityClassifier.isSystemService(URL(fileURLWithPath: "/usr/local/libexec/example")),
                    "Only known system service directories qualify.")
        let service = AudioApp(id: "example", name: "Service", processes: [7], active: true, sourceDevices: [])
        let regular = AudioApp(id: "com.apple.example", name: "Player", processes: [8], active: true, sourceDevices: [])
        try require(!AppIdentityClassifier.isSystemComponent(regular), "An identifier alone is not system service evidence.")
        var visibility = PanelAppVisibility()
        let now = ContinuousClock.now
        func rows(show: Bool = false, pin: Bool = false, configured: Bool = false, warning: Bool = false,
                  ignore: Bool = false, paused: Bool = false) -> [String] {
            var policy = AudioManagementPolicy()
            if ignore { policy.ignored = [service.id] }
            return visibility.rows(paused ? [regular] : [service, regular],
                                   pinned: pin ? [service.id: PinnedApplication(service)] : [:],
                                   policy: policy, now: now, showSystemProcesses: show,
                                   configured: { configured && $0 == service.id },
                                   isSystemComponent: { $0.id == service.id },
                                   needsAttention: { warning && $0.id == service.id },
                                   isRunning: { _ in true }).map(\.id)
        }
        try require(rows() == [regular.id] && rows(show: true) == [service.id, regular.id]
                    && rows(paused: true) == [regular.id], "The switch must also cover recently paused services.")
        try require(rows(pin: true).contains(service.id) && rows(configured: true).contains(service.id)
                    && rows(warning: true).contains(service.id), "Preserve pins, user settings and route warnings.")
        try require(rows(show: true, ignore: true) == [regular.id], "Showing services cannot override Ignore.")
        print("PASS: system component classification, display preference, unknown owners, recent rows and exceptions")
    }

    private static func checkPinnedApplicationVisibility() throws {
        let idle = AudioApp(
            id: "local.tests.pinned", name: "Pinned Player", url: URL(fileURLWithPath: "/Applications/Pinned Player.app"),
            processes: [81], active: false, sourceDevices: []
        )
        let other = AudioApp(
            id: "local.tests.other", name: "Other Player", url: nil,
            processes: [], active: false, sourceDevices: []
        )
        let pins = [idle.id: PinnedApplication(idle), other.id: PinnedApplication(other)]
        let stored = try JSONEncoder().encode(pins)
        let restored = try JSONDecoder().decode([String: PinnedApplication].self, from: stored)
        try require(restored == pins, "Pinned identities must survive a dictionary persistence round trip.")

        let now = ContinuousClock.now
        var visibility = PanelAppVisibility()
        func shown(_ apps: [AudioApp], _ seconds: Int, pins: [String: PinnedApplication] = [:],
                   running: Set<String> = [], warning: Bool = false) -> [AudioApp] {
            visibility.rows(apps, pinned: pins, policy: .init(), now: now.advanced(by: .seconds(seconds)),
                            needsAttention: { _ in warning }, isRunning: { running.contains($0) })
        }
        let routedRows = routingApps([idle], preferences: [:])
        let snapshotRows = includeInactiveDiscovery(routedRows, discovered: [idle])
        try require(shown(snapshotRows, 0).isEmpty, "Never active idle clients stay hidden.")
        let mixed = shown(snapshotRows, 0, pins: restored)
        try require(mixed == [idle, other] && visibility.offlineFavorites == [other.id],
                    "Prefer the discovered favorite and include the offline one once.")
        let silent = shown([], 0, pins: restored, running: [idle.id])
        try require(silent.count == 2 && visibility.offlineFavorites == [other.id],
                    "A running favorite without an audio stream is not offline.")
        let exitedDuringFailure = visibility.retainedRows(silent, pinned: restored, policy: .init(),
                                                           isRunning: { _ in false })
        try require(visibility.offlineFavorites == Set(restored.keys),
                    "Recheck silent favorites when discovery fails after exit.")
        let relaunched = visibility.retainedRows(exitedDuringFailure, pinned: restored, policy: .init(),
                                                 isRunning: { $0 == idle.id })
        try require(relaunched.count == 2 && visibility.offlineFavorites == [other.id],
                    "Refresh running status even during consecutive failures.")
        try require(visibility.retainedRows(relaunched, pinned: [:], policy: .init(), isRunning: { _ in false }).isEmpty,
                    "Removing silent favorites during a failed scan leaves no placeholders.")
        let liveAndFavorite = shown([idle], 0, pins: restored)
        let retained = visibility.retainedRows(liveAndFavorite, pinned: [:], policy: .init(), isRunning: { _ in false })
        try require(retained.map(\.id) == [idle.id] && retained[0].processes.isEmpty,
                    "Keep previously discovered identities without stale processes on failure.")
        let offline = shown([], 0, pins: restored)
        try require(offline.count == 2 && offline.allSatisfy { $0.processes.isEmpty && !$0.active }
                    && visibility.offlineFavorites == Set(restored.keys), "Keep favorites after exit.")
        try require(shown([], 0).isEmpty, "Removing offline favorites removes their rows.")
        try require(!shouldManageRoute(idle, preference: nil), "Pinning must not start processing.")
        var active = idle
        active.active = true
        let web = AudioApp(id: "com.apple.WebKit.GPU.unresolved.1", name: "Web", processes: [91],
                           active: true, sourceDevices: [9])
        var quiet = web
        quiet.active = false
        try require(shown([quiet], 0).isEmpty && !visibility.hasUnidentifiedWebAudio, "No hint for idle WebKit")
        try require(shown([web], 0).isEmpty && visibility.hasUnidentifiedWebAudio, "WebKit is a hint, not a slider")
        try require(shown([web, active], 0) == [active] && visibility.hasUnidentifiedWebAudio,
                    "Preserve the controllable app without assigning the web stream to it")
        try require(shown([web], 0, warning: true) == [web], "Do not hide a real route warning")
        try require(shown([quiet], 8).isEmpty && !visibility.hasUnidentifiedWebAudio, "Expire the hint after a pause")
        visibility = PanelAppVisibility()
        try require(shown([active], 1) == [active] && shown([idle], 8) == [idle], "Brief pauses keep the row.")
        try require(shown([idle], 9).isEmpty && shown([idle], 9, warning: true) == [idle],
                    "Idle rows expire without suppressing safety failures.")
        try require(shown([active], 10) == [active] && shown([], 11).isEmpty, "Exit bypasses grace.")
        try require(shown([idle], 12, pins: restored) == [idle, other], "Relaunch replaces only the matching placeholder.")
        let exited = other
        try require(!shouldHoldInactiveSource(idle, preference: nil), "A pin alone must not prepare a mute tap.")
        try require(!shouldHoldInactiveSource(idle, preference: Preference(volume: 50, name: idle.name)),
                    "Ordinary idle volume adjustment needs no mute tap.")
        let explicit = Preference(outputUID: headset.uid, name: idle.name)
        let editedRows = routingApps(snapshotRows, preferences: [idle.id: explicit])
        try require(editedRows == [idle], "Editing a known idle pin routes the live row before another HAL scan.")
        try require(shouldHoldInactiveSource(editedRows[0], preference: explicit)
                    && !shouldManageRoute(idle, preference: explicit)
                    && decideRoute(explicit, devices: [speaker], defaultID: speaker.id) == .wait,
                    "An idle explicit destination keeps source protection without starting output; missing UID cannot fall back.")
        try require(shouldHoldInactiveSource(idle, preference: Preference(muted: true, name: idle.name)),
                    "An idle source saved as muted must be eligible for source mute before resuming.")
        try require(shouldHoldInactiveSource(idle, preference: Preference(volume: 0, name: idle.name)),
                    "A saved zero slider value must also protect the first frames.")
        try require(!shouldHoldInactiveSource(exited, preference: explicit),
                    "An exited source has no live process to suppress.")

        var volumeOnly = Preference(volume: 50, name: idle.name)
        try require(!shouldManageRoute(idle, preference: volumeOnly), "Idle customization waits without starting a route.")
        var playing = idle
        playing.active = true
        try require(shouldManageRoute(playing, preference: volumeOnly), "Customization becomes eligible when output IO starts.")
        try require(!shouldManageRoute(playing, preference: nil), "A playing pin alone still does not start a route.")
        try require(!shouldManageRoute(exited, preference: volumeOnly), "An exited application's saved volume must not open a route.")
        volumeOnly.resetVolume()
        try require(!shouldManageRoute(playing, preference: volumeOnly), "Resetting a pin's only customization must stop requiring a managed route.")
    }

    private static func checkPinnedOrder() throws {
        let a = "local.tests.pin.a"
        let b = "local.tests.pin.b"
        let c = "local.tests.pin.c"
        let d = "local.tests.pin.d"
        var pins = [b: PinnedApplication(name: "Player"), a: PinnedApplication(name: "Player"),
                    c: PinnedApplication(name: "Console")]

        let migrated = PinnedOrder(pins: pins)
        try require(migrated.ids == [c, a, b], "Legacy pins sort by saved name and then Bundle ID.")
        var order = PinnedOrder(saved: [b, "local.tests.ghost", b], pins: pins)
        try require(order.ids == [b, c, a], "Repair preserves the first valid occurrence and appends missing pins.")
        let first = AudioApp(id: a, name: "Player", processes: [1], active: true, sourceDevices: [])
        let second = AudioApp(id: b, name: "Player", processes: [2], active: false, sourceDevices: [])
        let ordinary = AudioApp(id: d, name: "Other", processes: [3], active: true, sourceDevices: [])
        try require(order.arrange([ordinary, first, second]) == [second, first, ordinary],
                    "Use existing pin order even with identical names and missing pins.")
        pins.removeValue(forKey: b)
        order = PinnedOrder(saved: order.ids, pins: pins)
        try require(order.arrange([ordinary, first, second]) == [first, ordinary, second],
                    "Unpin preserves ordinary row order.")
        pins[b] = PinnedApplication(second)
        try require(PinnedOrder(saved: order.ids, pins: pins).ids == [c, a, b], "New pins append.")
    }

    private static func checkLegacyPreferenceIdentity() throws {
        let old = Data(#"{"local.tests.identity":{"name":"Old Identity","appPath":"/Applications/Old Identity.app","volume":100,"muted":false},"local.tests.adjusted":{"name":"Old Adjusted","appPath":"/Applications/Old Adjusted.app","volume":41,"muted":true,"outputUID":"headset"}}"#.utf8)
        let preferences = try JSONDecoder().decode([String: Preference].self, from: old)
        guard let identity = preferences["local.tests.identity"], let adjusted = preferences["local.tests.adjusted"] else {
            throw CheckFailure(description: "The legacy preferences dictionary lost an application.")
        }
        try require(!identity.customized && identity.outputName == nil, "Display identity alone must not become an audio customization.")
        try require(adjusted.customized && adjusted.volume == 41 && adjusted.muted && adjusted.outputUID == headset.uid && adjusted.outputName == nil,
                    "Legacy customized preferences must decode without the newly remembered display name.")
        let migrated = restoredRoutingPreferences(preferences)
        try require(migrated == ["local.tests.adjusted": adjusted], "Loading old preferences removes identity-only entries and preserves the explicit route.")
        let encoded = try JSONEncoder().encode(preferences)
        let roundTrip = try JSONDecoder().decode([String: Preference].self, from: encoded)
        try require(roundTrip == preferences, "Writing previously stored preferences must preserve their decoded meaning.")

        try require(routingApps([], preferences: preferences).isEmpty, "Legacy settings cannot create processes.")
        let identityOnly = AudioApp(
            id: "local.tests.identity", name: identity.name, url: identity.appPath.map { URL(fileURLWithPath: $0) },
            processes: [82], active: true, sourceDevices: [speaker.id]
        )
        try require(!shouldManageRoute(identityOnly, preference: identity), "Legacy identity alone must not make a live process eligible for routing.")
    }

    private static func checkResetVolumePreservesOutput() throws {
        var saved = Preference(volume: 34, muted: true, outputUID: headset.uid, name: "Test Source")
        saved.outputName = "Remembered Headphones"
        saved.resetVolume()
        try require(saved.volume == 100 && !saved.muted && saved.gain == 1, "Restoring volume must restore 100% and clear mute.")
        try require(saved.outputUID == headset.uid && saved.outputName == "Remembered Headphones" && saved.customized,
                    "Restoring volume must preserve the explicit output UID and remembered name.")
        try require(decideRoute(saved, devices: [speaker], defaultID: speaker.id) == .wait,
                    "A missing explicit output must still wait after volume reset.")
        try require(decideRoute(saved, devices: [speaker, headset], defaultID: speaker.id) == .explicit(headset.id),
                    "The reset preference must still use its explicit output when available.")
    }

    private static func checkLocalDiagnosticPrivacy() throws {
        let diagnostic = LocalDiagnostics(version: "0.1.3", build: "4", mixGlideConsent: .declined,
                                          processingEnabled: false, visibleOutputCount: 1,
                                          renderingRouteCount: 0, explicitRouteCount: 1,
                                          waitingExplicitRouteCount: 1, routeStateUncertain: true,
                                          outputs: [.init(isDefault: true, transport: "bluetooth", profile: "stereo",
                                                          inputChannels: 0, outputChannels: 2, sampleRateHz: 48000)],
                                          failures: [.init(stage: .outputStart, code: -32, retryPending: true)])
        guard let text = diagnostic.clipboardText(),
              let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw CheckFailure(description: "Diagnostic JSON is malformed.")
        }
        let keys: Set<String> = ["version", "build", "mixGlideConsent", "systemAudioPermission",
                                 "processingEnabled", "visibleOutputCount", "renderingRouteCount",
                                 "explicitRouteCount", "waitingExplicitRouteCount", "routeStateUncertain",
                                 "outputs", "failures"]
        let output = (json["outputs"] as? [[String: Any]])?.first ?? [:]
        let failure = (json["failures"] as? [[String: Any]])?.first ?? [:]
        try require(Set(output.keys) == ["isDefault", "transport", "profile", "inputChannels", "outputChannels", "sampleRateHz"]
                    && Set(failure.keys) == ["stage", "code", "retryPending"], "Unexpected device or failure fields")
        try require(Set(json.keys) == keys, "Only fixed fields and counters belong on the clipboard.")
        try require(json["systemAudioPermission"] as? String == "unknown"
                    && json["mixGlideConsent"] as? String == "declined",
                    "In-app refusal must not be labelled as system denial.")
        try require(diagnosticRouteIsUncertain(currentRevision: 2, appliedRevision: 1, controllerUncertain: false),
                    "An older snapshot cannot certify counts after a pending edit or pause.")
        try require(diagnosticRouteIsUncertain(currentRevision: 2, appliedRevision: 2, controllerUncertain: true),
                    "An applied revision with a route error is still uncertain.")
        try require(!diagnosticRouteIsUncertain(currentRevision: 2, appliedRevision: 2, controllerUncertain: false),
                    "Matching healthy snapshot does not need the uncertainty flag.")
        print("PASS: diagnostics allow-list and distinct in-app consent / unknown system authorization")
    }

    private static func checkFloatFormatContract() throws {
        var stereo = AudioStreamBasicDescription()
        stereo.mSampleRate = 48_000
        stereo.mFormatID = kAudioFormatLinearPCM
        stereo.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        stereo.mBytesPerPacket = 8
        stereo.mFramesPerPacket = 1
        stereo.mBytesPerFrame = 8
        stereo.mChannelsPerFrame = 2
        stereo.mBitsPerChannel = 32
        try require(HAL.isFloat(stereo), "Packed native Float32 interleaved stereo must be accepted.")

        var planar = stereo
        planar.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        planar.mBytesPerPacket = 4
        planar.mBytesPerFrame = 4
        try require(HAL.isFloat(planar), "Packed native Float32 planar stereo must be accepted.")

        func tapOffset(_ format: AudioStreamBasicDescription, start: UInt32,
                       channels: UInt32 = 2, verified: Bool = false) -> UInt32? {
            try? HAL.tapInputOffset(format: format, start: start, channels: channels, verifiedSingleTap: verified)
        }
        try require(tapOffset(stereo, start: 1) == 0 && tapOffset(planar, start: 3, verified: true) == 0,
                    "A sole verified stereo tap begins at zero in the callback buffer list.")
        var invalidTap = stereo
        invalidTap.mBitsPerChannel = 16
        try require(tapOffset(stereo, start: 3) == nil && tapOffset(stereo, start: 0, verified: true) == nil
                    && tapOffset(stereo, start: 3, channels: 4, verified: true) == nil
                    && tapOffset(invalidTap, start: 3, verified: true) == nil,
                    "Never infer a stereo tap from ambiguous numbering, extra channels or invalid samples.")
        print("PASS: sole tap buffer offset, device numbering and format guards")

        func profile(_ streams: [(UInt32, AudioStreamBasicDescription)], channels: UInt32? = 2,
                     inputs: Int? = 0) -> OutputProfile {
            .classify(inputCount: inputs, configuredChannels: channels, streams: streams)
        }
        try require(profile([(1, stereo)]) == .stereo && profile([(1, planar)]) == .stereo, "Stereo preflight")
        var mono = planar
        mono.mChannelsPerFrame = 1
        try require(OutputProfile.canIsolateMonoInput(transport: kAudioDeviceTransportTypeBluetooth, physical: mono, output: stereo)
                    && OutputProfile.canIsolateMonoInput(transport: kAudioDeviceTransportTypeUSB, physical: mono, output: stereo)
                    && !OutputProfile.canIsolateMonoInput(transport: kAudioDeviceTransportTypeVirtual, physical: mono, output: stereo)
                    && !OutputProfile.canIsolateMonoInput(transport: kAudioDeviceTransportTypeUSB, physical: stereo, output: stereo)
                    && !OutputProfile.canIsolateMonoInput(transport: kAudioDeviceTransportTypeBluetooth, physical: mono, output: mono),
                    "Only known mono hardware and stereo playback qualify for verification")
        func isolated(_ formats: [AudioStreamBasicDescription], _ starts: [UInt32]) -> Int? {
            HAL.isolatedTapIndex(physical: mono, expected: stereo, formats: formats, starts: starts)
        }
        try require(isolated([mono, stereo], [1, 2]) == 1 && isolated([stereo, mono], [1, 3]) == 0
                    && isolated([stereo, stereo], [1, 3]) == nil && isolated([mono, stereo], [1, 3]) == nil
                    && isolated([mono, mono, stereo], [1, 2, 3]) == nil && isolated([mono, planar], [1, 2]) == nil,
                    "Duplex requires unique provenance, matching formats and contiguous starts")
        print("PASS: duplex admission, ambiguous source rejection and stream order")
        try require(profile([(1, mono), (2, mono)]) == .splitStereo, "Two contiguous mono streams")
        try require(profile([(1, mono), (3, mono)]) == .channelLayout, "Gaps must fail")
        try require(profile([(1, stereo)], channels: 6) == .channelLayout, "Reject surround")
        try require(profile([(1, stereo)], inputs: nil) == .unverified, "Unknown input metadata")
        try require(profile([(1, stereo)], inputs: 1) == .inputStreams, "Unverified duplex is still gated")
        var other = mono
        other.mSampleRate = 44100
        try require(profile([(1, mono), (2, other)]) == .mixedRates, "Reject inconsistent sample rates")
        other.mSampleRate = .infinity
        try require(profile([(1, mono), (2, other)]) == .sampleFormat, "Reject invalid rates")
        for reason in [OutputProfile.inputStreams, .unverified, .channelLayout, .sampleFormat, .mixedRates] {
            let blocked = OutputDevice(id: 23, uid: "test", name: "Test", profile: reason)
            try require(decideRoute(Preference(name: "App"), devices: [blocked], defaultID: 23) == .wait &&
                        decideRoute(Preference(outputUID: "test", name: "App"), devices: [speaker, blocked],
                                    defaultID: speaker.id) == .wait && blocked.menuTitle != blocked.name,
                        "Disabled devices must explain the restriction without falling back")
        }
        print("PASS: stereo, planar, split mono, channels, rates, unverified and duplex device eligibility")

        var invalid = stereo
        invalid.mFormatFlags |= kAudioFormatFlagIsBigEndian
        try require(!HAL.isFloat(invalid), "Non-native byte order must be rejected before raw Float32 rendering.")
        invalid = stereo
        invalid.mBytesPerFrame = 4
        invalid.mBytesPerPacket = 4
        try require(!HAL.isFloat(invalid), "An inconsistent interleaved stride must be rejected.")
    }

    private static func checkFirstBufferAndSingleChannelInput() throws {
        guard let render = AMCreate(48_000, 0) else {
            throw CheckFailure(description: "Render state could not be created with lock-free atomics.")
        }
        defer { AMDestroy(render) }

        let frameCount = 1_024
        var input = (0..<(frameCount * 2)).map { $0.isMultiple(of: 2) ? Float(1) : Float(0) }
        var output = [Float](repeating: -1, count: input.count)
        func renderBuffer(withInput: Bool = true) -> OSStatus {
            input.withUnsafeMutableBytes { samples in
                output.withUnsafeMutableBytes { rendered in
                    var inList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(samples.count), mData: withInput ? samples.baseAddress : nil)
                    )
                    var outList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(rendered.count), mData: rendered.baseAddress)
                    )
                    return AMIOProc(0, nil, &inList, nil, &outList, nil, UnsafeMutableRawPointer(render))
                }
            }
        }

        AMSetGain(render, 0)
        try require(renderBuffer() == noErr, "The first synthetic callback failed.")
        try require(output.allSatisfy { $0 == 0 }, "An initially muted route must render silence from its first frame.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount), "Signal on one input channel must count even when output is muted.")

        AMSetGain(render, 0.37)
        try require(renderBuffer() == noErr, "The synthetic unmute callback failed.")
        try require(output.allSatisfy { $0 >= 0 && $0 <= 0.37 }, "Unmute must not exceed the configured gain.")
        try require(output.indices.filter { !$0.isMultiple(of: 2) }.allSatisfy { output[$0] == 0 }, "The silent channel must stay silent.")
        try require(abs(output[output.count - 2] - 0.37) < 0.000_001, "The sounding channel must reach the restored gain.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount * 2), "Single-channel signal must be counted through unmute.")

        input = input.indices.map { $0.isMultiple(of: 2) ? Float(0) : Float(-1) }
        try require(renderBuffer() == noErr, "The right-only synthetic callback failed.")
        try require(output[output.count - 2] == 0, "A right-only input must leave the left channel silent.")
        try require(abs(output[output.count - 1] + 0.37) < 0.000_001, "A right-only input must keep its channel and polarity.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount * 3), "Right-only signal must also be counted.")

        try require(renderBuffer(withInput: false) == noErr, "The null-input callback failed.")
        try require(output.allSatisfy { $0 == 0 }, "A missing input buffer must clear output.")
        try require(AMCallbacks(render) == 4, "A no-input callback must still count as an IO callback.")
        try require(AMRenderedFrames(render) == UInt64(frameCount * 3), "A no-input callback must not count as rendered frames.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount * 3), "A no-input callback must not count as source signal.")
    }
}
