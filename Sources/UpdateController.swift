import AppKit
import Combine
#if !LOCAL_BETA && !DEBUG && !PRODUCTION_PANEL
import Sparkle
#endif

/// Only the distribution step adds a signed feed configuration. Local builds
/// still offer a browser link, without starting Sparkle or touching its defaults.
@MainActor final class UpdateController: NSObject, ObservableObject {
    enum Availability { case local, ready, unavailable }
    static let releases = URL(string: "https://github.com/ximatai/MixGlide/releases")!

    @Published private(set) var availability = Availability.local
    @Published private(set) var canCheck = false
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var availableVersion: String?

    @Published private var checking = false

    var actionTitle: String {
        guard availability == .ready else { return L10n.text("View Releases on GitHub") }
        if let availableVersion { return L10n.text("Update to %@…", availableVersion) }
        return checking && !canCheck ? L10n.text("Checking for Updates…") : L10n.text("Check for Updates…")
    }

    #if !LOCAL_BETA && !DEBUG && !PRODUCTION_PANEL
    private var controller: SPUStandardUpdaterController?
    private var audioInUse: () -> Bool = { false }

    func start(audioInUse: @escaping () -> Bool) {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        self.audioInUse = audioInUse
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                      userDriverDelegate: self)
        let updater = controller.updater
        do {
            try updater.start()
        } catch {
            availability = .unavailable
            return
        }
        self.controller = controller
        availability = .ready
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticallyChecks)
        updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func check() {
        guard canCheck, let controller else { return }
        NSApp.activate()
        // Sparkle may bring an existing update window forward instead of fetching a feed.
        checking = !controller.updater.sessionInProgress
        controller.checkForUpdates(nil)
    }
    #else
    func start(audioInUse: @escaping () -> Bool) {}
    func setAutomaticChecks(_ enabled: Bool) {}
    func check() {}
    #if PRODUCTION_PANEL
    func previewDistribution(version: String? = nil, canCheck: Bool = true, checking: Bool = false) {
        availability = .ready
        self.canCheck = canCheck
        self.checking = checking
        automaticallyChecks = true
        lastCheck = .now
        availableVersion = version
    }
    #endif
    #endif
}

#if !LOCAL_BETA && !DEBUG && !PRODUCTION_PANEL
extension UpdateController: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        checking = false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        checking = false
    }

    // Background checks on a dockless app should never take focus during a call.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                             andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        checking = false
        if !handleShowingUpdate { availableVersion = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        availableVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        checking = false
        availableVersion = nil
    }

    // Recheck at installation time. Audio may have started during the download.
    // An accepted relaunch uses AppDelegate's normal async shutdown path.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        guard audioInUse() else { return true }
        let alert = NSAlert()
        alert.messageText = L10n.text("Restart MixGlide to update?")
        alert.informativeText = L10n.text("Audio processing will pause briefly. Apps may play at their original, louder volume until MixGlide restarts.")
        alert.addButton(withTitle: L10n.text("Later"))
        alert.addButton(withTitle: L10n.text("Update and Restart"))
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }
}
#endif
