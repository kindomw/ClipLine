import AppKit

/// A transparent strip along the top of the screen that floats over every
/// app and every Space except full screen ones, never takes focus, and lets clicks pass through
/// everywhere except over the photos.
final class LinePanel: NSPanel {
    init(content: NSView) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        // Every Space, full screen ones included. Whether the line comes down
        // over a full screen app is up to the user, see FullScreen.showLineOver.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isMovable = false
        becomesKeyOnlyIfNeeded = true
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        let container = LinePanelContainerView()
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        contentView = container
    }

    private weak var hoveredCard: GrabView?

    /// The hosting view knows the transformed bounds after the pin tilts, scrolls or animates.
    /// Reconcile hover here too: ordering a click-through panel under a still pointer can
    /// enable mouse events without generating a new AppKit mouseEntered event.
    func updateCardUnderPointer(_ screenPoint: NSPoint?) -> Bool {
        let hit = screenPoint.flatMap { point -> GrabView? in
            guard let contentView, let parent = contentView.superview else { return nil }
            let local = parent.convert(convertPoint(fromScreen: point), from: nil)
            var view = contentView.hitTest(local)
            while let current = view {
                if let card = current as? GrabView { return card }
                view = current.superview
            }
            return nil
        }
        if hoveredCard !== hit {
            hoveredCard?.setPointerInside(false)
            hoveredCard = hit
        }
        hit?.setPointerInside(true)
        return hit != nil
    }

    /// Two-finger swipes and the scroll wheel, for moving along a long line.
    var onScroll: ((NSEvent) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, let onScroll {
            onScroll(event)
        } else {
            super.sendEvent(event)
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The line hangs on the screen you are using, which is the one with the
    /// pointer: that is where you just took the screenshot.
    static func screenUnderPointer() -> NSScreen? {
        screen(containing: NSEvent.mouseLocation) ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { point.y > $0.frame.minY && TopEdge.contains(point, in: $0.frame) }
            ?? NSScreen.screens.first { TopEdge.contains(point, in: $0.frame) }
    }

    func placeOnScreen(_ screen: NSScreen? = nil) {
        guard let screen = screen ?? Self.screenUnderPointer() else { return }
        let visible = screen.visibleFrame
        let safe = screen.safeAreaInsets
        let left = max(visible.minX, screen.frame.minX + safe.left)
        let right = min(visible.maxX, screen.frame.maxX - safe.right)
        let top = TopEdge.menuBand(screen: screen.frame, visible: visible,
                                   minimumHeight: max(NSStatusBar.system.thickness, safe.top)).minY
        let target = NSRect(x: left, y: top - Layout.panelHeight,
                            width: max(0, right - left), height: Layout.panelHeight)
        if frame != target { setFrame(target, display: true) }
    }
}


private final class LinePanelContainerView: NSView {
    private var cursorTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTracking { removeTrackingArea(cursorTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
    }
}

enum TopEdge {
    static func menuBand(screen: NSRect, visible: NSRect, minimumHeight: CGFloat) -> NSRect {
        let height = max(minimumHeight, screen.maxY - visible.maxY)
        return NSRect(x: screen.minX, y: screen.maxY - height, width: screen.width, height: height)
    }

    static func revealBand(_ bar: NSRect) -> NSRect {
        bar.insetBy(dx: bar.width * 0.30, dy: 0)
    }

    // Unflipped screen coordinates put the boundary of the top pixel at maxY.
    static func contains(_ point: NSPoint, in rect: NSRect) -> Bool {
        point.x >= rect.minX && point.x < rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }
}
