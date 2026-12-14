import AppKit

// The menu bar app has no File menu to dispatch the standard Close shortcut.
// Handle it only in the window receiving the event, never through a global monitor.
@MainActor final class MixerWindow: NSWindow {
    var closesOnEscape = false

    func presentFromMixer() {
        // The menu panel is nonactivating. Activation can still be pending when
        // AppKit orders this window, so raise it once at its normal level.
        collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }

    // A settings form can have no SwiftUI focus after dismissing a sheet.
    // Give sheets and input methods first use of Escape. The scenes window
    // has its own navigation, so it never opts in.
    override func sendEvent(_ event: NSEvent) {
        if closesOnEscape, event.type == .keyDown,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           event.charactersIgnoringModifiers == "\u{1b}", attachedSheet == nil,
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
            if !event.isARepeat { performClose(nil) }
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.type == .keyDown, modifiers == .command,
              event.charactersIgnoringModifiers?.lowercased() == "w", attachedSheet == nil else {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat { performClose(nil) }
        return true
    }
}
