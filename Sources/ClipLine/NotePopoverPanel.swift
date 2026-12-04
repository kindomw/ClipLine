import AppKit
import Carbon
import Combine
import SwiftUI

@MainActor
final class NotePopoverState: ObservableObject {
    @Published var query = ""
    @Published var selectedID: ClipboardNote.ID?
    @Published var expandedID: ClipboardNote.ID?
    @Published var copiedID: ClipboardNote.ID?
    @Published var preview: ClipboardNote?
    @Published var isPresented = false
    @Published var anchorX: CGFloat = 0.5
    @Published var focusRequest = 0
    @Published var focusOnOpen = true
    @Published var error: String?

    var hoveredID: ClipboardNote.ID?
    var previewURL: URL?

    func reset() {
        query = ""
        selectedID = nil
        expandedID = nil
        copiedID = nil
        hoveredID = nil
        error = nil
        focusRequest += 1
    }
}

@MainActor
final class NotePopoverPanel: NSPanel, NSWindowDelegate {
    static let preferredPreviewHeight: CGFloat = 480

    private let store: NoteStore
    private let pasteboard: NSPasteboard
    private let state = NotePopoverState()
    private var anchorFrame: NSRect?
    private var monitors: [Any] = []
    private var selectionChange: AnyCancellable?
    private var closing: DispatchWorkItem?
    private var copyFeedback: DispatchWorkItem?

    var onVisibilityChange: (Bool) -> Void = { _ in }
    var onCopyConfirmed: () -> Void = {}

    private(set) var isOpen = false

    init(store: NoteStore, pasteboard: NSPasteboard = .general, captureEnabled: @escaping () -> Bool) {
        self.store = store
        self.pasteboard = pasteboard
        let initial = NSRect(x: 0, y: 0, width: 350, height: 140)
        super.init(contentRect: initial, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        appearance = AppAppearance.shared.mode.nsAppearance
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        delegate = self

        let host = NSHostingView(rootView: NotePopoverView(
            store: store, state: state, captureEnabled: captureEnabled,
            onCopy: { [weak self] note in self?.copy(note) },
            onClosePreview: { [weak self] in self?.endPreview() }))
        host.sizingOptions = []
        contentView = host

        selectionChange = Publishers.CombineLatest3(store.$notes, state.$query, state.$expandedID)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                self.reposition()
            }

        NotificationCenter.default.addObserver(
            forName: AppAppearance.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appearance = AppAppearance.shared.mode.nsAppearance
            }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var isEditingSearch: Bool {
        isOpen && (firstResponder is NSTextView || !state.query.isEmpty)
    }

    func show(anchor: NSRect?, focusSearch: Bool = true) {
        guard !isOpen else { return }
        closing?.cancel()
        closing = nil
        copyFeedback?.cancel()
        copyFeedback = nil
        endPreview(refocus: false)
        anchorFrame = anchor
        state.focusOnOpen = focusSearch
        state.reset()
        reposition()
        ignoresMouseEvents = false
        isOpen = true
        if focusSearch {
            makeKeyAndOrderFront(nil)
        } else {
            orderFrontRegardless()
        }
        installMonitors()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            self.state.isPresented = true
        }
        onVisibilityChange(true)
    }

    func dismiss(animated: Bool = true) {
        guard isOpen || isVisible else { return }
        closing?.cancel()
        copyFeedback?.cancel()
        copyFeedback = nil
        endPreview(refocus: false)
        removeMonitors()
        let wasOpen = isOpen
        isOpen = false
        state.isPresented = false
        ignoresMouseEvents = true
        if wasOpen { onVisibilityChange(false) }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let work = DispatchWorkItem { [weak self] in self?.orderOut(nil) }
            closing = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
        } else {
            orderOut(nil)
        }
    }

    func updateAnchor(_ anchor: NSRect?) {
        anchorFrame = anchor
        if isOpen { reposition() }
    }

    private var filtered: [ClipboardNote] {
        store.filtered(query: state.query)
    }

    private func reposition() {
        let anchorScreen = anchorFrame.flatMap { anchor in
            LinePanel.screen(containing: NSPoint(x: anchor.midX, y: anchor.midY))
        }
        guard let screen = anchorScreen ?? LinePanel.screenUnderPointer() else { return }
        let menuBottom = TopEdge.menuBand(screen: screen.frame, visible: screen.visibleFrame,
                                        minimumHeight: max(NSStatusBar.system.thickness, screen.safeAreaInsets.top)).minY
        let top = min(anchorFrame.map { $0.minY - 6 } ?? menuBottom - 6, menuBottom)
        let center = anchorFrame?.midX ?? screen.visibleFrame.midX
        let idealHeight = state.preview != nil ? Self.preferredPreviewHeight : NotePopoverView.preferredHeight(filtered, expandedID: state.expandedID)
        let target = Self.placement(center: center, top: top, idealHeight: idealHeight,
                                    screen: screen.frame, visible: screen.visibleFrame)
        let anchorX = min(1, max(0, (center - target.minX) / target.width))
        if state.anchorX != anchorX { state.anchorX = anchorX }
        if frame != target { setFrame(target, display: true) }
    }

    static func placement(center: CGFloat, top: CGFloat, idealHeight: CGFloat, screen: CGRect, visible: CGRect) -> CGRect {
        let width = min(350, max(1, visible.width - 12))
        let height = min(idealHeight, screen.height * 0.65, max(1, top - visible.minY - 6))
        let x = min(max(center - width / 2, visible.minX + 6), visible.maxX - width - 6)
        return CGRect(x: x.rounded(), y: top - height, width: width, height: height)
    }

    private func copy(_ note: ClipboardNote) {
        guard isOpen, state.copiedID == nil else { return }
        guard store.copy(note.id, to: pasteboard) else {
            state.error = L("Could not copy this note.")
            return
        }
        state.error = nil
        state.copiedID = note.id
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.dismiss()
            self.onCopyConfirmed()
        }
        copyFeedback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    override func cancelOperation(_ sender: Any?) {
        if state.preview != nil { endPreview() } else { dismiss() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard isOpen, anchorFrame?.contains(NSEvent.mouseLocation) != true else { return }
        dismiss()
    }

    private func installMonitors() {
        removeMonitors()
        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissIfOutside() }
        }) { monitors.append(outside) }

        if let local = NSEvent.addLocalMonitorForEvents(matching: [mouse, .keyDown], handler: { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                return event.window === self && self.handleKey(event) ? nil : event
            }
            self.dismissIfOutside()
            return event
        }) { monitors.append(local) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func dismissIfOutside() {
        let point = NSEvent.mouseLocation
        if !frame.contains(point), anchorFrame?.contains(point) != true { dismiss() }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape:
            cancelOperation(nil)
            return true
        case kVK_Space:
            if state.preview != nil { endPreview(); return true }
            guard let id = state.selectedID ?? (state.query.isEmpty ? state.hoveredID : nil),
                  let note = filtered.first(where: { $0.id == id }) else { return false }
            showPreview(note)
            return true
        case kVK_UpArrow, kVK_DownArrow:
            let notes = filtered
            guard state.preview == nil, !notes.isEmpty else { return false }
            let step = event.keyCode == kVK_UpArrow ? -1 : 1
            let current = state.selectedID.flatMap { id in notes.firstIndex { $0.id == id } }
            let next = current.map { max(0, min(notes.count - 1, $0 + step)) } ?? 0
            state.selectedID = notes[next].id
            makeFirstResponder(nil)
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard state.preview == nil, let id = state.selectedID,
                  let note = filtered.first(where: { $0.id == id }) else { return false }
            copy(note)
            return true
        default:
            return false
        }
    }

    private func showPreview(_ note: ClipboardNote) {
        endPreview(refocus: false)
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("ClipLine-Preview-\(UUID().uuidString)")
        let url = parent.appendingPathComponent(L("Clipboard note")).appendingPathExtension("txt")
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(note.text.utf8).write(to: url, options: .atomic)
            state.previewURL = url
        } catch {
            try? FileManager.default.removeItem(at: parent)
        }
        state.preview = note
        reposition()
    }

    private func endPreview(refocus: Bool = true) {
        guard state.preview != nil else { return }
        state.preview = nil
        if let url = state.previewURL { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        state.previewURL = nil
        if refocus {
            state.focusRequest += 1
            reposition()
        }
    }

}
