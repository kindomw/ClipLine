import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Bridges each photo to AppKit's drag and drop, so it can be dragged into
/// any app as a real file. Each destination means one thing:
///
/// - An app gets a copy, and the photo stays on the line.
/// - Finder can move captures. Documents dragged out are offered as copies.
/// - The Trash discards it.
/// - Nowhere that accepts it: the photo flies back to the line.
///
/// Click copies, double click opens, press and hold opens Markup, the corner
/// cross discards.
struct GrabArea: NSViewRepresentable {
    let item: Pegged
    let line: Line
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> GrabView {
        let view = GrabView()
        configure(view)
        return view
    }

    func updateNSView(_ view: GrabView, context: Context) {
        configure(view)
    }

    private func configure(_ view: GrabView) {
        let id = item.id
        let line = line
        let isRecording = item.isRecording
        view.url = item.url
        view.dragImage = item.thumb
        defer { view.refreshCorner() }
        view.isHeld = item.held
        view.onHover = onHover
        view.toolTip = L("Shift-click to select photos")
        view.onSelect = { line.toggleSelection(id) }
        // Pressing a selected photo keeps the selection, so it can be
        // dragged as a group; a plain click on it clears it when released.
        view.onPlainPress = { if !line.selectedIDs.contains(id) { line.clearSelection() } }
        view.onPlainClick = { line.clearSelection() }
        view.onHangBack = { line.onHangBack?(id) }
        view.onClick = { line.copy(id) }
        view.onDoubleClick = { line.openFile(id) }
        view.onDragStart = { line.draggingID = id }
        view.onDragEnd = {
            line.draggingID = nil
            // Moved into a folder: it is saved where you wanted it.
            line.prune()
        }
        // A photo selected with others drags them all, and they go to the
        // Trash together.
        let inGroup = { line.selectedIDs.contains(id) && line.selectedIDs.count > 1 }
        view.dragGroup = { inGroup() ? line.selectedItems.map { ($0.url, $0.thumb) } : [] }
        view.onTrash = {
            if inGroup() { line.trash(line.selectedItems.map(\.id)) } else { line.trash(id) }
        }
        view.onLongPress = { line.markup(id) }
        view.onForceClick = { line.quickLook(id) }
        view.onPressChange = { pressed in line.pressedID = pressed ? id : nil }
        // The corner cross is a control of its own, above the drag responder,
        // so it takes the click before the card starts a drag or a copy.
        view.onCorner = { line.removeFromCorner(id) }
        // Drawn as the card is drawn: faded until the pointer is over it.
        view.showsCorner = { !item.held && !item.falling && !item.flying }
        view.cornerDimmed = { [weak view] in view?.isPointerInside != true }
        view.menuProvider = { [weak view] in
            if line.selectedIDs.contains(id) {
                return selectionMenu(line.selectedItems, from: view)
            }
            line.clearSelection()
            let menu = NSMenu()
            // Items say themselves whether they can be used.
            menu.autoenablesItems = false
            menu.addItem(ClosureMenuItem(L("Copy")) { line.copy(id) })
            menu.addItem(ClosureMenuItem(L("Copy Path")) { line.copyPath([id]) })
            menu.addItem(ClosureMenuItem(L("Open")) { line.openFile(id) })
            menu.addItem(ClosureMenuItem(L("Quick Look")) { line.quickLook(id) })
            if !isRecording {
                menu.addItem(ClosureMenuItem(L("Hold")) { line.onHold?(id) })
            }
            if !isRecording {
                menu.addItem(ClosureMenuItem(L("Markup")) { line.markup(id) })
            }
            menu.addItem(ClosureMenuItem(L("Show in Finder")) { line.reveal(id) })
            if let view, let url = view.url, let window = view.window {
                // Sending it away is a section of its own.
                menu.addItem(.separator())
                let card = window.convertToScreen(view.convert(view.bounds, to: nil))
                // Once the menu has closed, so the panel opens on its own.
                let share = ClosureMenuItem(L("Share…")) {
                    DispatchQueue.main.async { Share.shared.show(url, from: card) }
                }
                // The icon macOS uses for Share everywhere.
                share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
                menu.addItem(share)
                menu.addItem(.separator())
            }
            let item = line.items.first(where: { $0.id == id })
            let kept = item?.kept == true
            if !kept {
                menu.addItem(ClosureMenuItem(L("Pin")) { line.pin(id) })
            } else if item?.byHand == false {
                menu.addItem(ClosureMenuItem(L("Unpin")) { line.unpin(id) })
            }
            let inInbox = line.isInInbox(id)
            menu.addItem(saveToDesktopItem([id]))
            menu.addItem(.separator())
            if kept {
                // A pinned photo never goes to the Trash from here. One hung
                // by hand comes down; one pinned from the line is unpinned above.
                if item?.byHand == true {
                    menu.addItem(ClosureMenuItem(L("Take down")) { line.discard(id) })
                }
            } else if inInbox {
                menu.addItem(ClosureMenuItem(L("Discard")) { line.discard(id) })
            } else {
                menu.addItem(ClosureMenuItem(L("Take down")) { line.discard(id) })
                menu.addItem(ClosureMenuItem(L("Move to Trash")) { line.trash(id) })
            }
            let left = ClosureMenuItem(L("Take down everything to the left")) { line.takeDown(id, toTheLeft: true) }
            left.isEnabled = !line.neighbours(of: id, toTheLeft: true).isEmpty
            menu.addItem(left)
            let right = ClosureMenuItem(L("Take down everything to the right")) { line.takeDown(id, toTheLeft: false) }
            right.isEnabled = !line.neighbours(of: id, toTheLeft: false).isEmpty
            menu.addItem(right)
            return menu
        }
    }

    /// A menu captures the selection when it opens. New photos arriving
    /// while it is open cannot become part of an action by accident.
    private func selectionMenu(_ photos: [Pegged], from view: GrabView?) -> NSMenu {
        let ids = photos.map(\.id)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let count = NSMenuItem(title: String(format: L("%d selected"), photos.count), action: nil, keyEquivalent: "")
        count.isEnabled = false
        menu.addItem(count)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(L("Copy")) { line.copy(ids) })
        menu.addItem(ClosureMenuItem(L("Copy Paths")) { line.copyPath(ids) })
        menu.addItem(ClosureMenuItem(L("Open")) { line.open(ids) })
        menu.addItem(ClosureMenuItem(L("Show in Finder")) { line.reveal(ids) })
        if let view, let window = view.window {
            let card = window.convertToScreen(view.convert(view.bounds, to: nil))
            menu.addItem(.separator())
            let share = ClosureMenuItem(L("Share…")) {
                DispatchQueue.main.async { Share.shared.show(photos.map(\.url), from: card) }
            }
            share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            menu.addItem(share)
        }
        menu.addItem(.separator())
        if photos.contains(where: { !$0.kept }) {
            menu.addItem(ClosureMenuItem(L("Pin")) { line.pin(ids) })
        }
        if photos.contains(where: { $0.kept && !$0.byHand }) {
            menu.addItem(ClosureMenuItem(L("Unpin")) { line.unpin(ids) })
        }
        menu.addItem(saveToDesktopItem(ids))
        menu.addItem(.separator())
        let inInbox = photos.allSatisfy { !$0.kept && line.isInInbox($0.id) }
        let discard = ClosureMenuItem(inInbox ? L("Discard") : L("Take down")) { line.discard(ids) }
        discard.isEnabled = line.canDiscard(ids)
        menu.addItem(discard)
        return menu
    }

    /// Keep the action discoverable for a single photo too, and explain
    /// why other source folders are not handled by this action.
    private func saveToDesktopItem(_ ids: [UUID]) -> NSMenuItem {
        // Preserve the single-photo action, including a photo held in hand.
        let single = ids.count == 1 ? ids.first : nil
        let enabled = single.map { line.canSaveToDesktop($0) } ?? line.canSaveToDesktop(ids)
        let title = enabled ? L("Save to Desktop") : L("Save to Desktop (inbox or Desktop only)")
        let item = ClosureMenuItem(title) {
            if let single { line.saveToDesktop(single) } else { line.saveToDesktop(ids) }
        }
        item.isEnabled = enabled
        return item
    }
}

/// HeroUI-style CloseButton with exact Lucide CircleX 14×14pt vector path inside an 18×18pt hit target.
private final class HeroCloseButton: NSButton {
    private let containerLayer = CALayer()
    private let hoverLayer = CALayer()
    private let iconLayer = CAShapeLayer()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        imagePosition = .noImage
        autoresizingMask = []
        wantsLayer = true
        layer?.masksToBounds = false

        let side: CGFloat = GrabView.crossDiameter
        containerLayer.frame = CGRect(x: 0, y: 0, width: side, height: side)
        containerLayer.cornerRadius = side / 2
        containerLayer.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
        containerLayer.opacity = 0.85

        hoverLayer.frame = containerLayer.bounds
        hoverLayer.cornerRadius = side / 2
        hoverLayer.backgroundColor = NSColor.white.withAlphaComponent(0.24).cgColor
        hoverLayer.opacity = 0
        containerLayer.addSublayer(hoverLayer)

        let iconSize: CGFloat = 14
        let iconOrigin = (side - iconSize) / 2
        iconLayer.frame = CGRect(x: iconOrigin, y: iconOrigin, width: iconSize, height: iconSize)
        iconLayer.path = Self.lucideCircleXPath(size: iconSize)
        iconLayer.strokeColor = NSColor.white.cgColor
        iconLayer.fillColor = nil
        iconLayer.lineWidth = 1.35
        iconLayer.lineCap = .round
        iconLayer.lineJoin = .round
        containerLayer.addSublayer(iconLayer)

        layer?.addSublayer(containerLayer)
    }

    required init?(coder: NSCoder) { nil }

    private static func lucideCircleXPath(size: CGFloat) -> CGPath {
        let s = size / 24.0
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: 2 * s, y: 2 * s, width: 20 * s, height: 20 * s))
        path.move(to: CGPoint(x: 9 * s, y: 9 * s))
        path.addLine(to: CGPoint(x: 15 * s, y: 15 * s))
        path.move(to: CGPoint(x: 15 * s, y: 9 * s))
        path.addLine(to: CGPoint(x: 9 * s, y: 15 * s))
        return path
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        containerLayer.contentsScale = scale
        hoverLayer.contentsScale = scale
        iconLayer.contentsScale = scale
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateVisualState(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateVisualState(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateVisualState(animated: true)
    }

    override func mouseDragged(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if isPressed != inside {
            isPressed = inside
            updateVisualState(animated: true)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateVisualState(animated: true)
        if inside { sendAction(action, to: target) }
    }

    private func updateVisualState(animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.15 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        containerLayer.opacity = (isHovered || isPressed) ? 1.0 : 0.85
        hoverLayer.opacity = isPressed ? 0.35 : (isHovered ? 1.0 : 0.0)
        containerLayer.backgroundColor = isPressed
            ? NSColor.black.withAlphaComponent(0.38).cgColor
            : NSColor.black.withAlphaComponent(0.22).cgColor
        containerLayer.setAffineTransform(isPressed ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity)
        CATransaction.commit()
    }
}

final class GrabView: NSView, NSDraggingSource {
    static var isDragging = false
    /// Fixed 18×18pt close button anchored at (top: 6pt, leading: 6pt).
    static let crossInset: CGFloat = 6
    static let crossDiameter: CGFloat = 18
    /// A photo's menu is open. It reaches past the line, so the line waits.
    static var isShowingMenu = false

    var url: URL?
    var dragImage: NSImage?
    /// Every photo that drags along with this one, when it is selected with
    /// others. Empty for a drag of its own.
    var dragGroup: () -> [(URL, NSImage)] = { [] }
    /// Held in your hand: only its faded trace is on the line, and a click
    /// on it is all it answers, to bring the photo back.
    var isHeld = false
    var onHover: (Bool) -> Void = { _ in }
    var onHangBack: () -> Void = {}
    var onSelect: () -> Void = {}
    var onPlainPress: () -> Void = {}
    var onPlainClick: () -> Void = {}
    var onClick: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    var onDragStart: () -> Void = {}
    var onDragEnd: () -> Void = {}
    var onTrash: () -> Void = {}
    var onLongPress: () -> Void = {}
    var onForceClick: () -> Void = {}
    var onPressChange: (Bool) -> Void = { _ in }
    var menuProvider: () -> NSMenu = { NSMenu() }
    /// What the corner cross does, and whether it is there at all.
    var onCorner: () -> Void = {}
    var showsCorner: () -> Bool = { true }
    var cornerDimmed: () -> Bool = { false }

    private var downPoint: NSPoint?
    private var startedDrag = false
    private var dragCopiesExternalMedia = false
    private var holdTimer: Timer?
    private var didLongPress = false
    private var hoverExitWork: DispatchWorkItem?

    /// The corner cross. It is a real button so it takes its own click
    /// before the card beneath it starts a drag or a copy.
    private(set) var corner: NSButton?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let button = HeroCloseButton(frame: NSRect(x: 0, y: 0, width: Self.crossDiameter, height: Self.crossDiameter))
        button.target = self
        button.action = #selector(cornerClicked)
        button.toolTip = L("Take down")
        button.setAccessibilityLabel(L("Take down"))
        button.setAccessibilityRole(.button)
        addSubview(button)
        corner = button
    }

    @objc private func cornerClicked() { onCorner() }

    /// Fixed 18×18pt frame anchored at (top: 6, leading: 6) of the card.
    private var cornerFrame: NSRect {
        let y = isFlipped ? Self.crossInset : bounds.height - Self.crossInset - Self.crossDiameter
        return NSRect(x: Self.crossInset, y: y,
                      width: Self.crossDiameter, height: Self.crossDiameter)
    }

    func refreshCorner() {
        guard let corner else { return }
        let shown = showsCorner()
        if shown { corner.frame = cornerFrame }
        if corner.isHidden == shown { corner.isHidden = !shown }
    }

    override func layout() {
        super.layout()
        refreshCorner()
    }
    required init?(coder: NSCoder) { nil }
    /// A click copies only once it is clear it is not the first half of a
    /// double click, which opens the photo and must leave the clipboard alone.
    private static var clickTimer: Timer?
    private static var lastClick: (file: URL, window: Int, point: NSPoint, timestamp: TimeInterval)?

    /// How long you hold before Markup opens. Long enough not to fire on a
    /// slow click, short enough to feel deliberate.
    private static let holdDuration: TimeInterval = 0.45

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pointerTracking: NSTrackingArea?
    private var pointerInside = false
    /// The pointer is over the card, which brings the corner cross out.
    var isPointerInside: Bool { pointerInside }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways,
                                                            .inVisibleRect, .enabledDuringMouseDrag],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    private var isMouseActuallyInside: Bool {
        guard let window else { return false }
        let local = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        return bounds.insetBy(dx: -2, dy: -2).contains(local)
    }

    private func updateCursor() {
        guard let window else { return }
        let local = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        if bounds.contains(local) {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor()
    }

    override func mouseEntered(with event: NSEvent) {
        setPointerInside(true)
        updateCursor()
    }
    override func mouseExited(with event: NSEvent) { setPointerInside(false) }
    override func mouseMoved(with event: NSEvent) {
        setPointerInside(true)
        updateCursor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hoverExitWork?.cancel()
            hoverExitWork = nil
            pointerInside = false
            onHover(false)
        }
        refreshCorner()
    }

    func setPointerInside(_ inside: Bool) {
        if inside {
            hoverExitWork?.cancel()
            hoverExitWork = nil
            updateCursor()
            guard !pointerInside else { return }
            pointerInside = true
            onHover(true)
            refreshCorner()
        } else {
            if isMouseActuallyInside { return }
            guard pointerInside, hoverExitWork == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hoverExitWork = nil
                if self.isMouseActuallyInside { return }
                self.pointerInside = false
                self.onHover(false)
                self.refreshCorner()
            }
            hoverExitWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }

    override func mouseDown(with event: NSEvent) {
        // A nonactivating panel can lose AppKit's click count when its hit region
        // changes between presses. Pair only pending clicks on the same file.
        let paired = Self.lastClick.map {
            Self.clickTimer?.isValid == true && $0.file == url && $0.window == event.windowNumber
                && (0...NSEvent.doubleClickInterval).contains(event.timestamp - $0.timestamp)
                && hypot(event.locationInWindow.x - $0.point.x, event.locationInWindow.y - $0.point.y) <= 4
        } ?? false
        Self.lastClick = nil
        Self.clickTimer?.invalidate()
        Self.clickTimer = nil
        if event.modifierFlags.contains(.shift) {
            downPoint = nil
            endPress()
            if !isHeld { onSelect() }
            return
        }
        onPlainPress()
        if isHeld {
            downPoint = nil
            onHangBack()
            return
        }
        if event.clickCount == 2 || paired {
            downPoint = nil
            onDoubleClick()
            return
        }
        downPoint = event.locationInWindow
        startedDrag = false
        didLongPress = false
        onPressChange(true)
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: Self.holdDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.downPoint != nil, !self.startedDrag else { return }
                self.didLongPress = true
                self.onPressChange(false)
                self.onLongPress()
            }
        }
    }

    /// A force click on a trackpad opens Quick Look, as it does in Finder.
    /// It counts instead of the click and of a long press.
    override func pressureChange(with event: NSEvent) {
        guard event.stage == 2, downPoint != nil, !startedDrag, !didLongPress else { return }
        didLongPress = true
        endPress()
        onForceClick()
    }

    private func endPress() {
        holdTimer?.invalidate()
        holdTimer = nil
        onPressChange(false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, !startedDrag, let url else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4, !didLongPress else { return }
        startedDrag = true

        let group = dragGroup()
        let attachments = group.count > 1 ? group.map { ($0.0, Optional($0.1)) } : [(url, dragImage)]
        let urls = attachments.map { $0.0 }
        dragCopiesExternalMedia = urls.contains { !$0.standardizedFileURL.path.hasPrefix(Inbox.folder.standardizedFileURL.path + "/") }
        let paths = urls.map { (($0 as NSURL).filePathURL ?? $0).path }
        let base = imageFrame()
        let items = attachments.enumerated().map { index, attachment in
            let writer = Self.dragWriter(for: attachment.0, filenames: index == 0 ? paths : [])
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(base.offsetBy(dx: CGFloat(index) * 6, dy: CGFloat(-index) * 6),
                                  contents: attachment.1)
            return item
        }

        // AppKit can enter its drag tracking loop immediately.
        GrabView.isDragging = true
        onDragStart()
        endPress()
        let session = beginDraggingSession(with: items, event: event, source: self)
        if items.count > 1 { session.draggingFormation = .pile }
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    // AppKit maps this UTI back to NSFilenamesPboardType for legacy readers.
    private static let filenamesType = NSPasteboard.PasteboardType(UTType(tag: "NSFilenamesPboardType",
        tagClass: UTTagClass(rawValue: "com.apple.nspboard-type"), conformingTo: nil)!.identifier)

    static func dragWriter(for url: URL, filenames: [String] = []) -> NSPasteboardWriting {
        // A concrete NSURL lets AppKit vend a file attachment and grant the receiving
        // app access during a drop. Finder clipboard URLs may initially be file references.
        let resolved = ((url as NSURL).filePathURL ?? url).resolvingSymlinksInPath().standardizedFileURL
        let native = resolved as NSURL
        guard !filenames.isEmpty else { return native }
        let item = NSPasteboardItem()
        item.setPropertyList(filenames, forType: filenamesType)
        item.setString(resolved.absoluteString, forType: .fileURL)
        return item
    }

    override func mouseUp(with event: NSEvent) {
        endPress()
        if downPoint != nil && !startedDrag && !didLongPress && event.clickCount == 1 {
            onPlainClick()
            // Waits as long as the system lets a second click count as a double click.
            Self.clickTimer?.invalidate()
            // The copy goes ahead even if the line redraws this view meanwhile.
            if let url { Self.lastClick = (url, event.windowNumber, event.locationInWindow, event.timestamp) }
            let copy = onClick
            let timer = Timer(timeInterval: NSEvent.doubleClickInterval, repeats: false) { _ in
                MainActor.assumeIsolated {
                    Self.clickTimer = nil
                    copy()
                }
            }
            // Keeps time while a menu or a drag runs the loop in another mode.
            RunLoop.main.add(timer, forMode: .common)
            Self.clickTimer = timer
        }
        downPoint = nil
        didLongPress = false
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !isHeld else { return }
        Self.clickTimer?.invalidate()
        Self.clickTimer = nil
        endPress()
        // The menu runs until it closes, and the line stays down meanwhile.
        GrabView.isShowingMenu = true
        NSMenu.popUpContextMenu(menuProvider(), with: event, for: self)
        GrabView.isShowingMenu = false
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        guard context == .outsideApplication else { return [] }
        return dragCopiesExternalMedia ? .copy : [.copy, .move, .delete]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        GrabView.isDragging = false
        startedDrag = false
        dragCopiesExternalMedia = false
        downPoint = nil
        log.notice("Drag ended with operation \(operation.rawValue, privacy: .public)")
        // Dropped on the Trash: macOS only tells us, we move the file.
        if operation.contains(.delete) {
            onDragEnd()
            onTrash()
            return
        }
        onDragEnd()
        // Finder finishes a move a moment later. Check again then, so a photo
        // saved into a folder leaves the line.
        if operation.contains(.move) {
            let done = onDragEnd
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { done() }
        }
    }

    /// The drag preview keeps the photo's aspect ratio inside the card.
    private func imageFrame() -> NSRect {
        guard let size = dragImage?.size, size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}
