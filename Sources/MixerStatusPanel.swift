import AppKit
import SwiftUI

/// Becoming key must not activate the app in the middle of a menu's first click.
@MainActor final class MixerStatusPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private weak var anchor: NSStatusBarButton?
    private var monitors: [Any] = []
    private var menus: Set<ObjectIdentifier> = []
    private var pendingClose = false
    private var pendingSize: CGSize?

    init(anchor: NSStatusBarButton) {
        self.anchor = anchor
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
    }

    func show<Content: View>(_ content: Content) {
        guard let anchor, let window = anchor.window, let screen = window.screen else { return }
        let button = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let bounds = screen.frame.insetBy(dx: 6, dy: 0)
        let root = content.fixedSize()
            .padding(.top, 6)
            .background(.regularMaterial)
            .clipShape(PanelOutline(anchorX: button.midX, screen: bounds))
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
                guard let self, self.isVisible else { return }
                // Moving the menu's anchor during tracking can cancel the selection.
                if !self.menus.isEmpty { self.pendingSize = size }
                else { self.resize(to: size) }
            }
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        contentViewController = host
        resize(to: host.sizeThatFits(in: screen.visibleFrame.size))
        host.view.layoutSubtreeIfNeeded()
        makeKeyAndOrderFront(nil)
        observeDismissal()
    }

    private func resize(to size: CGSize) {
        guard let anchor, let window = anchor.window, let screen = window.screen else { return }
        let button = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let x = PanelOutline.leftEdge(width: size.width, anchorX: button.midX, screen: screen.frame.insetBy(dx: 6, dy: 0))
        let target = CGRect(x: x, y: button.minY - size.height, width: size.width, height: size.height)
        guard frame != target else { return }
        setFrame(target, display: true)
        invalidateShadow()
    }

    private func observeDismissal() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuBegan), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuEnded), name: NSMenu.didEndTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(environmentChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(switchedApp), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(environmentChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.checkClick(event, local: true) }
            return event
        }) { monitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.checkClick(event, local: false) }
        }) { monitors.append(global) }
    }

    private func checkClick(_ event: NSEvent, local: Bool) {
        // The status item's own action toggles the panel. Keep sheets and child popovers inside.
        if let window = event.window, window === anchor?.window { return }
        var parent = event.window
        while let window = parent {
            if window === self { return }
            parent = window.sheetParent ?? window.parent
        }
        if local, !menus.isEmpty {
            guard let window = event.window, window.level < .popUpMenu else { return }
        }
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
        // A system-hosted status item can also generate a windowless global
        // mouse-down before its action. Do not close and immediately reopen.
        if let anchor, let window = anchor.window,
           window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).contains(point) { return }
        if !frame.contains(point) { outsideInteraction() }
    }

    @objc private func switchedApp(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        outsideInteraction()
    }

    @objc private func environmentChanged(_ note: Notification) { outsideInteraction() }

    private func outsideInteraction() {
        guard isVisible, attachedSheet == nil else { return }
        if menus.isEmpty { close() } else { pendingClose = true }
    }

    @objc private func menuBegan(_ note: Notification) {
        if let menu = note.object as? NSMenu { menus.insert(ObjectIdentifier(menu)) }
    }

    @objc private func menuEnded(_ note: Notification) {
        guard let menu = note.object as? NSMenu, menus.remove(ObjectIdentifier(menu)) != nil, menus.isEmpty else { return }
        if pendingClose { outsideInteraction() }
        else if let size = pendingSize { resize(to: size) }
        pendingSize = nil
        pendingClose = false
    }

    override func cancelOperation(_ sender: Any?) {
        if menus.isEmpty, attachedSheet == nil { close() }
    }

    override func close() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        NotificationCenter.default.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        super.close()
    }
}

private struct PanelOutline: Shape {
    let anchorX: CGFloat
    let screen: CGRect

    static func leftEdge(width: CGFloat, anchorX: CGFloat, screen: CGRect) -> CGFloat {
        max(screen.minX, min((anchorX - width / 2).rounded(), screen.maxX - width))
    }

    func path(in rect: CGRect) -> Path {
        let x = min(rect.width - 28, max(28, anchorX - Self.leftEdge(width: rect.width, anchorX: anchorX, screen: screen)))
        var path = Path(roundedRect: CGRect(x: 0, y: 6, width: rect.width, height: rect.height - 6),
                        cornerRadius: 20, style: .continuous)
        path.move(to: CGPoint(x: x - 10, y: 6))
        path.addCurve(to: CGPoint(x: x, y: 0), control1: CGPoint(x: x - 5, y: 6), control2: CGPoint(x: x - 3, y: 0))
        path.addCurve(to: CGPoint(x: x + 10, y: 6), control1: CGPoint(x: x + 3, y: 0), control2: CGPoint(x: x + 5, y: 6))
        path.closeSubpath()
        return path
    }
}
