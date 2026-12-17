import AppKit
import SwiftUI

/// The window owns positioning. Views only need the mode and the available height.
@MainActor @Observable final class PanelPlacement {
    static let gripHeight: CGFloat = 26
    fileprivate weak var window: MixerStatusPanel?
    fileprivate var anchorX: CGFloat = 0
    fileprivate var bounds: CGRect = .zero
    fileprivate(set) var detached = false
    fileprivate(set) var alwaysOnTop = true
    fileprivate var height: CGFloat = 0
    var contentHeight: CGFloat { height - (detached ? Self.gripHeight : 0) }
    func closeIfTransient() { window?.closeIfTransient() }
    func toggleMode() { window?.setDetached(!detached) }
    func toggleAlwaysOnTop() { window?.toggleAlwaysOnTop() }
}

/// Becoming key must not activate the app in the middle of a menu's first click.
@MainActor final class MixerStatusPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private weak var anchor: NSStatusBarButton?
    private var monitors: [Any] = []
    private var menus: Set<ObjectIdentifier> = []
    private var pendingClose = false
    private var pendingSize: CGSize?

    let placement = PanelPlacement()
    private let defaults: UserDefaults?
    // The original pin preference described detachment. Keep it for existing installs.
    private static let topKey = "MixGlide.PanelAlwaysOnTop"
    private static let detachedKey = "MixGlide.PanelPinned"
    private static let pointKey = "MixGlide.PanelTopLeft"
    private var topLeft: CGPoint?
    private var dragging = false

    init(anchor: NSStatusBarButton, defaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.anchor = anchor
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        placement.window = self
        placement.alwaysOnTop = defaults?.object(forKey: Self.topKey) as? Bool ?? true
        if let point = defaults?.string(forKey: Self.pointKey) {
            let saved = NSPointFromString(point)
            if saved.x.isFinite && saved.y.isFinite { topLeft = saved }
        }
        configure(detached: defaults?.bool(forKey: Self.detachedKey) == true)
    }

    private func configure(detached: Bool) {
        placement.detached = detached
        updateLevel()
        collectionBehavior = detached ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                                    : [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
    }

    private func updateLevel() {
        level = placement.detached ? (placement.alwaysOnTop ? .floating : .normal) : .statusBar
    }

    fileprivate func toggleAlwaysOnTop() {
        guard placement.detached else { return }
        placement.alwaysOnTop.toggle()
        updateLevel()
        defaults?.set(placement.alwaysOnTop, forKey: Self.topKey)
    }

    func setDetached(_ detached: Bool) {
        guard detached != placement.detached else { return }
        pendingClose = false
        if detached && topLeft == nil { topLeft = CGPoint(x: frame.minX, y: frame.maxY) }
        if !detached, let anchor, let screen = anchor.window?.screen {
            updateAnchor(anchor, screen: screen)
        }
        configure(detached: detached)
        defaults?.set(detached, forKey: Self.detachedKey)
        resize(to: frame.size)
    }

    func closeIfTransient() {
        if !placement.detached { close() }
    }

    private func updateAnchor(_ button: NSStatusBarButton, screen: NSScreen) {
        guard let window = button.window else { return }
        placement.anchorX = window.convertToScreen(button.convert(button.bounds, to: nil)).midX
        placement.bounds = screen.frame.insetBy(dx: 6, dy: 0)
        placement.height = screen.visibleFrame.height
    }

    func show<Content: View>(_ content: Content) {
        guard let anchor, let screen = anchor.window?.screen else { return }
        updateAnchor(anchor, screen: screen)
        placement.height = targetScreen(fallback: screen).visibleFrame.height
        let root = PanelChrome(content: content, placement: placement)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
                guard let self, self.isVisible else { return }
                // Moving the menu's anchor during tracking can cancel the selection.
                if self.dragging || !self.menus.isEmpty { self.pendingSize = size }
                else { self.resize(to: size) }
            }
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        contentViewController = host
        resize(to: host.sizeThatFits(in: screen.visibleFrame.size))
        host.view.layoutSubtreeIfNeeded()
        presentPanel()
        observeDismissal()
    }

    private var usesNormalLevel: Bool { placement.detached && !placement.alwaysOnTop }

    private func presentPanel() {
        makeKeyAndOrderFront(nil)
        // A nonactivating panel can otherwise drop behind the active app again.
        // Raise it once without changing its level or activating MixGlide.
        if usesNormalLevel { orderFrontRegardless() }
    }

    func recallOrClose() {
        if usesNormalLevel && isCovered {
            presentPanel()
        } else {
            close()
        }
    }

    // Only ordinary windows can be overtaken without changing the panel level.
    // Query once per invocation. Quartz uses a top-left origin on the primary screen.
    private var isCovered: Bool {
        guard let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenAboveWindow, .excludeDesktopElements], CGWindowID(windowNumber)
              ) as? [[String: Any]] else { return !occlusionState.contains(.visible) }
        let rect = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY,
                          width: frame.width, height: frame.height)
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == NSWindow.Level.normal.rawValue,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let other = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return !rect.intersection(other).isEmpty
        }
    }

    private func targetScreen(fallback: NSScreen) -> NSScreen {
        guard placement.detached, let topLeft else { return fallback }
        let point = CGPoint(x: topLeft.x + 1, y: topLeft.y - 1)
        return NSScreen.screens.first { $0.frame.contains(point) } ?? fallback
    }

    static func clamped(topLeft: CGPoint, size: CGSize, visible: CGRect) -> CGRect {
        let x = max(visible.minX, min(topLeft.x, visible.maxX - size.width))
        let y = min(visible.maxY, max(topLeft.y, visible.minY + size.height))
        return CGRect(origin: CGPoint(x: x, y: y - size.height), size: size)
    }

    private func resize(to size: CGSize) {
        guard !dragging, let screen = anchor?.window?.screen ?? NSScreen.main else { return }
        let x = PanelOutline.leftEdge(width: size.width, anchorX: placement.anchorX, screen: placement.bounds)
        let y = anchor.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)).minY }
            ?? screen.visibleFrame.maxY
        let target: CGRect
        if placement.detached {
            let visible = targetScreen(fallback: screen).visibleFrame
            if placement.height != visible.height { placement.height = visible.height }
            target = Self.clamped(topLeft: topLeft ?? .init(x: x, y: y), size: size, visible: visible)
        } else {
            target = CGRect(x: x, y: y - size.height, width: size.width, height: size.height)
        }
        guard frame != target else { return }
        setFrame(target, display: true)
        invalidateShadow()
    }

    fileprivate func movePanel(to point: CGPoint, pointer: CGPoint, finished: Bool) {
        guard placement.detached else { return }
        dragging = !finished
        if !finished {
            setFrameTopLeftPoint(point)
            return
        }
        let visible = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? screen ?? NSScreen.main)?.visibleFrame
        let size = pendingSize ?? frame.size
        pendingSize = nil
        if let visible {
            let target = Self.clamped(topLeft: point, size: size, visible: visible)
            topLeft = CGPoint(x: target.minX, y: target.maxY)
        } else { topLeft = point }
        resize(to: size)
        if let topLeft { defaults?.set(NSStringFromPoint(topLeft), forKey: Self.pointKey) }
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
        guard !placement.detached else { return }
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

    @objc private func environmentChanged(_ note: Notification) {
        if placement.detached { resize(to: frame.size) }
        else { outsideInteraction() }
    }

    private func outsideInteraction() {
        guard !placement.detached, isVisible, attachedSheet == nil else { return }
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

struct MixerSurface<Outline: Shape>: View {
    let outline: Outline
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        if opaque {
            outline.fill(Color(nsColor: .windowBackgroundColor))
        } else {
            // Glass is composited separately. Give the window real alpha
            // across its silhouette so clicks cannot reach the app below.
            outline.fill(Color.black.opacity(0.02))
                .glassEffect(.regular, in: outline)
        }
    }
}

private struct PanelChrome<Content: View>: View {
    let content: Content
    let placement: PanelPlacement

    var body: some View {
        let outline = PanelOutline(anchorX: placement.anchorX, screen: placement.bounds, detached: placement.detached)
        content.environment(placement).fixedSize()
            .padding(.top, placement.detached ? 0 : 6)
            .background { MixerSurface(outline: outline) }
            .clipShape(outline)
    }
}

struct PanelGrip: View {
    // Keep the full button rectangles inside the curved window corners.
    static let sideInset: CGFloat = 18

    let placement: PanelPlacement
    let accent: Color

    var body: some View {
        HStack(spacing: 0) {
            control("xmark", title: L10n.text("Close")) { placement.window?.close() }
            Color.clear.frame(maxWidth: .infinity, minHeight: 24)
                .overlay(PanelDragHandle()).help(L10n.text("Drag to move the mixer"))
            control(placement.alwaysOnTop ? "pin.fill" : "pin",
                    title: placement.alwaysOnTop ? L10n.text("Turn Off Always on Top") : L10n.text("Always on Top")) {
                placement.toggleAlwaysOnTop()
            }
            .foregroundStyle(placement.alwaysOnTop ? accent : Color.secondary)
            control("menubar.arrow.up.rectangle", title: L10n.text("Return to Menu Bar"), action: placement.toggleMode)
        }
        .frame(height: 24)
        .overlay {
            Capsule().fill(.secondary.opacity(0.45)).frame(width: 38, height: 4)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .buttonStyle(.plain).padding(.horizontal, Self.sideInset).padding(.top, 2)
    }

    private func control(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .mixerHover(circleDiameter: 22)
        // Leave initial keyboard focus on the mixer's arrow-key navigation.
        .focusable(false)
        .focusEffectDisabled()
        .help(title).accessibilityLabel(title)
    }
}

private struct PanelDragHandle: NSViewRepresentable {
    final class Handle: NSView {
        private var offset = CGPoint.zero
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            offset = CGPoint(x: event.locationInWindow.x, y: event.locationInWindow.y - window.frame.height)
        }
        override func mouseDragged(with event: NSEvent) { move(event, finished: false) }
        override func mouseUp(with event: NSEvent) { move(event, finished: true) }
        private func move(_ event: NSEvent, finished: Bool) {
            guard let panel = window as? MixerStatusPanel else { return }
            let mouse = panel.convertPoint(toScreen: event.locationInWindow)
            panel.movePanel(to: CGPoint(x: mouse.x - offset.x, y: mouse.y - offset.y),
                            pointer: mouse, finished: finished)
        }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

private struct PanelOutline: Shape {
    let anchorX: CGFloat
    let screen: CGRect
    let detached: Bool

    static func leftEdge(width: CGFloat, anchorX: CGFloat, screen: CGRect) -> CGFloat {
        max(screen.minX, min((anchorX - width / 2).rounded(), screen.maxX - width))
    }

    func path(in rect: CGRect) -> Path {
        if detached { return Path(roundedRect: rect, cornerRadius: 26, style: .continuous) }
        let x = min(rect.width - 38, max(38, anchorX - Self.leftEdge(width: rect.width, anchorX: anchorX, screen: screen)))
        let body = Path(roundedRect: CGRect(x: 0, y: 6, width: rect.width, height: rect.height - 6),
                        cornerRadius: 26, style: .continuous)
        var path = Path()
        path.move(to: CGPoint(x: x - 10, y: 6))
        path.addCurve(to: CGPoint(x: x, y: 0), control1: CGPoint(x: x - 5, y: 6), control2: CGPoint(x: x - 3, y: 0))
        path.addCurve(to: CGPoint(x: x + 10, y: 6), control1: CGPoint(x: x + 3, y: 0), control2: CGPoint(x: x + 5, y: 6))
        path.closeSubpath()
        return body.union(path)
    }
}
