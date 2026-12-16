import AppKit
import SwiftUI

final class PreviewNavState: ObservableObject {
    @Published var selectedIndex: Int = -1
    func reset() { selectedIndex = -1 }
}

/// NSHostingView that actuates a click on its FIRST mouse-down even when its
/// window is not key. The hover preview panel is non-activating and is never
/// made key (see preview-ux.md — keying it during hover reintroduces the
/// typing freeze), so by default macOS swallows the first click just to key the
/// panel and the user has to click a window card twice. acceptsFirstMouse lets
/// the tap fire immediately without grabbing the keyboard during passive hover.
private final class FirstMouseHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class PreviewPanel: NSPanel, NSWindowDelegate {

    private var localMonitor: Any?
    private var globalMonitor: Any?
    let navState = PreviewNavState()
    private var storedWindows: [WindowInfo] = []
    private var storedOnSelect: ((WindowInfo) -> Void)?
    private var storedOnClose: ((WindowInfo) -> Void)?
    private var storedOnSnap: ((WindowInfo, SnapPosition) -> Void)?
    private var storedOnDismiss: (() -> Void)?
    private var storedOnHoverWindow: ((WindowInfo?) -> Void)?
    private var storedMetrics: PreviewMetrics?
    private var storedShowTitles = true
    private var storedBackgroundOpacity: CGFloat = 0.9
    private var storedUseAccentTint = true
    private var dismissGeneration = 0
    private var isDismissing = false
    /// AppKit still reports isVisible during the fade-out.
    var isPresenting: Bool { isVisible && !isDismissing }

    /// Gap kept between the panel and the Dock edge it sits against.
    private static let dockGap: CGFloat = 8
    /// Gap kept between the panel and the other edges of the screen.
    private static let screenMargin: CGFloat = 4

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        delegate = self
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // MARK: - Show

    func showPreview(
        windows: [WindowInfo],
        metrics: PreviewMetrics,
        showTitles: Bool,
        backgroundOpacity: CGFloat,
        useAccentTint: Bool,
        grabsKeyboard: Bool,
        reuse: Bool = false,
        near point: CGPoint,
        onSelect: @escaping (WindowInfo) -> Void,
        onClose: @escaping (WindowInfo) -> Void = { _ in },
        onSnap: @escaping (WindowInfo, SnapPosition) -> Void = { _, _ in },
        onDismiss: @escaping () -> Void,
        onHoverWindow: @escaping (WindowInfo?) -> Void = { _ in }
    ) {
        dismissGeneration &+= 1  // Invalidate any pending deferred cleanup
        // A panel mid fade-out still reports isVisible, but its alpha is heading
        // to 0 — reusing it would leave an invisible panel that eats clicks.
        // Take the fresh path instead, which fades in from 0 again.
        let isReusing = reuse && isPresenting
        isDismissing = false
        storedWindows = windows
        storedOnSelect = onSelect
        storedOnClose = onClose
        storedOnSnap = onSnap
        storedOnDismiss = onDismiss
        storedOnHoverWindow = onHoverWindow
        storedMetrics = metrics
        storedShowTitles = showTitles
        storedBackgroundOpacity = backgroundOpacity
        storedUseAccentTint = useAccentTint
        navState.reset()

        let content = PreviewContentView(
            windows: windows,
            metrics: metrics,
            showTitles: showTitles,
            backgroundOpacity: backgroundOpacity,
            useAccentTint: useAccentTint,
            onSelect: onSelect,
            onClose: onClose,
            onSnap: onSnap,
            onDismiss: onDismiss,
            onHoverWindow: onHoverWindow,
            navState: navState
        )
        if isReusing, let existing = contentView as? NSHostingView<AnyView> {
            // Reuse the live panel — swap content, no order-out, no re-fade.
            existing.rootView = AnyView(content)
            // NSHostingView.fittingSize lags one layout cycle behind a rootView
            // swap, so defer the reframe by one runloop to size to the NEW
            // content (window count can differ between apps).
            let gen = dismissGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible, self.dismissGeneration == gen else { return }
                existing.layoutSubtreeIfNeeded()
                let frame = self.calculateFrame(size: existing.fittingSize, nearPoint: point)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    self.animator().setFrame(frame, display: true)
                }
            }
            setupDismissMonitors(onDismiss: onDismiss)
            return
        }

        contentView = nil  // Release old hosting view before creating new one
        let hosting = FirstMouseHostingView(rootView: AnyView(content))
        contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        // Position for the content's real size. The hosting view grows the window to fit its
        // content regardless, so a capped size here only left wide panels off-centre and
        // hanging past the screen edge.
        let frame = calculateFrame(size: hosting.fittingSize, nearPoint: point)

        setFrame(frame, display: true)
        alphaValue = 0
        orderFrontRegardless()
        if grabsKeyboard { makeKey() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1
        }

        setupDismissMonitors(onDismiss: onDismiss)
    }

    /// Merge late-arriving thumbnails into the cards currently displayed. Windows
    /// that are no longer shown (card closed, or the panel moved on to another
    /// app) are ignored, so a stale capture can't replace the current content.
    func updateThumbnails(_ thumbnails: [CGWindowID: NSImage]) {
        guard isVisible, let metrics = storedMetrics,
              let onSelect = storedOnSelect,
              let onClose = storedOnClose,
              let onSnap = storedOnSnap,
              let onDismiss = storedOnDismiss,
              let onHoverWindow = storedOnHoverWindow else { return }

        var windows = storedWindows
        var changed = false
        for i in windows.indices {
            guard let thumbnail = thumbnails[windows[i].id] else { continue }
            windows[i].thumbnail = thumbnail
            changed = true
        }
        guard changed else { return }

        storedWindows = windows
        let content = PreviewContentView(
            windows: windows,
            metrics: metrics,
            showTitles: storedShowTitles,
            backgroundOpacity: storedBackgroundOpacity,
            useAccentTint: storedUseAccentTint,
            onSelect: onSelect,
            onClose: onClose,
            onSnap: onSnap,
            onDismiss: onDismiss,
            onHoverWindow: onHoverWindow,
            navState: navState
        )
        if let hosting = contentView as? NSHostingView<AnyView> {
            hosting.rootView = AnyView(content)
        }
    }

    /// Remove a single window card from the visible panel without re-fetching
    /// the window list or regenerating thumbnails. The panel is dismissed
    /// only when the last window is closed — a single remaining window stays
    /// visible so the user can still inspect or activate it.
    func removeWindow(id: CGWindowID) {
        guard isVisible, let metrics = storedMetrics,
              let onSelect = storedOnSelect,
              let onClose = storedOnClose,
              let onSnap = storedOnSnap,
              let onDismiss = storedOnDismiss,
              let onHoverWindow = storedOnHoverWindow else { return }

        let filtered = storedWindows.filter { $0.id != id }
        if filtered.isEmpty {
            dismissPanel()
            return
        }

        storedWindows = filtered

        // Reset keyboard selection — the index mapping changed after removal,
        // and the visible keySelected highlight would otherwise point at the
        // wrong card until the user re-navigates.
        navState.selectedIndex = -1

        let content = PreviewContentView(
            windows: filtered,
            metrics: metrics,
            showTitles: storedShowTitles,
            backgroundOpacity: storedBackgroundOpacity,
            useAccentTint: storedUseAccentTint,
            onSelect: onSelect,
            onClose: onClose,
            onSnap: onSnap,
            onDismiss: onDismiss,
            onHoverWindow: onHoverWindow,
            navState: navState
        )
        if let hosting = contentView as? NSHostingView<AnyView> {
            hosting.rootView = AnyView(content)
        }
    }

    // MARK: - Dismiss

    func dismissPanel(animated: Bool = true) {
        removeDismissMonitors()
        isDismissing = true
        let gen = dismissGeneration
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.animator().alphaValue = 0
            }, completionHandler: {
                guard self.dismissGeneration == gen else { return }
                self.orderOut(nil)
                self.isDismissing = false
                self.alphaValue = 1
                self.clearStoredState()
            })
        } else {
            orderOut(nil)
            isDismissing = false
            DispatchQueue.main.async {
                guard self.dismissGeneration == gen else { return }
                self.clearStoredState()
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // A keyboard-grabbing (click) preview lost key focus — e.g. user opened
        // our own Settings window. Dismiss it. Guarded against the re-entrant
        // resignKey that our own orderOut() fires during teardown.
        guard isPresenting else { return }
        storedOnDismiss?()
    }

    private func clearStoredState() {
        storedWindows = []
        storedMetrics = nil
        storedOnSelect = nil
        storedOnClose = nil
        storedOnSnap = nil
        storedOnDismiss = nil
        storedOnHoverWindow = nil
        contentView = nil
    }

    // MARK: - Positioning

    /// Use the display containing the Dock icon for both the row width and bitmap scale.
    func previewMetrics(_ preferred: CGFloat, count: Int, near point: CGPoint) -> PreviewMetrics {
        let screen = screenForCGPoint(point)
        let width = screen?.visibleFrame.width ?? .greatestFiniteMagnitude
        return PreviewMetrics(preferred: preferred, count: count, available: width - Self.dockGap * 2,
                              scale: screen?.backingScaleFactor ?? 2)
    }

    private func calculateFrame(size: NSSize, nearPoint: CGPoint) -> NSRect {
        guard let screen = screenForCGPoint(nearPoint) else {
            return NSRect(origin: .zero, size: size)
        }

        let screenFrame = screen.visibleFrame
        let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height

        // Convert CG (top-left origin) → Cocoa (bottom-left origin)
        // Must use primary screen height — CG origin is at top-left of primary screen
        let nsY = primaryH - nearPoint.y

        let dockPos = detectDockPosition(screen: screen)
        var origin: NSPoint

        switch dockPos {
        case .bottom:
            origin = NSPoint(x: nearPoint.x - size.width / 2, y: screenFrame.minY + Self.dockGap)
        case .left:
            origin = NSPoint(x: screenFrame.minX + Self.dockGap, y: nsY - size.height / 2)
        case .right:
            origin = NSPoint(x: screenFrame.maxX - size.width - Self.dockGap, y: nsY - size.height / 2)
        }

        // Clamp to visible area
        origin.x = max(screenFrame.minX + Self.screenMargin, min(origin.x, screenFrame.maxX - size.width - Self.screenMargin))
        origin.y = max(screenFrame.minY + Self.screenMargin, min(origin.y, screenFrame.maxY - size.height - Self.screenMargin))

        return NSRect(origin: origin, size: size)
    }

    private enum DockPosition { case bottom, left, right }

    private func detectDockPosition(screen: NSScreen) -> DockPosition {
        let full = screen.frame
        let vis = screen.visibleFrame
        if vis.minX - full.minX > 50 { return .left }
        if full.maxX - vis.maxX > 50 { return .right }
        return .bottom
    }

    private func screenForCGPoint(_ pt: CGPoint) -> NSScreen? {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        for screen in NSScreen.screens {
            if screen.frame.contains(NSPoint(x: pt.x, y: primaryH - pt.y)) { return screen }
        }
        return NSScreen.screens.first
    }

    // MARK: - Dismiss Monitors

    private func setupDismissMonitors(onDismiss: @escaping () -> Void) {
        removeDismissMonitors()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            guard let self, self.isVisible else { return }
            onDismiss()
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) {
            [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.type == .keyDown {
                switch event.keyCode {
                case 53: // Esc
                    onDismiss(); return nil
                case 123: // Left arrow
                    let idx = self.navState.selectedIndex
                    self.navState.selectedIndex = idx <= 0 ? 0 : idx - 1
                    return nil
                case 124: // Right arrow
                    let idx = self.navState.selectedIndex
                    let max = self.storedWindows.count - 1
                    self.navState.selectedIndex = idx < 0 ? 0 : min(idx + 1, max)
                    return nil
                case 36: // Enter
                    let idx = self.navState.selectedIndex
                    if idx >= 0, idx < self.storedWindows.count {
                        self.storedOnSelect?(self.storedWindows[idx])
                    }
                    return nil
                default: break
                }
            }
            if event.type == .leftMouseDown, event.window != self { onDismiss() }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
    }

    deinit { removeDismissMonitors() }
}
