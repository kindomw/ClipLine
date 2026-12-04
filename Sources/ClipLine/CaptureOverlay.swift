import AppKit
import Carbon
import Combine
import SwiftUI

enum CaptureTool: Equatable {
    case rectangle
    case arrow
    case mosaic
}

enum CaptureAspectRatio: String, CaseIterable, Identifiable, Equatable {
    case free
    case r9x16
    case r16x9
    case r4x3
    case r1x1

    var id: String { rawValue }

    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .r9x16: return 9.0 / 16.0
        case .r16x9: return 16.0 / 9.0
        case .r4x3: return 4.0 / 3.0
        case .r1x1: return 1.0
        }
    }

    var label: String {
        switch self {
        case .free: return L("Free")
        case .r9x16: return "9:16"
        case .r16x9: return "16:9"
        case .r4x3: return "4:3"
        case .r1x1: return "1:1"
        }
    }

    var badgeLabel: String? {
        self == .free ? nil : label
    }
}

enum CaptureColor: CaseIterable, Equatable, Identifiable {
    case red, yellow, blue, green

    var id: Self { self }

    var nsColor: NSColor {
        switch self {
        case .red: return NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1)
        case .yellow: return NSColor(srgbRed: 1.0, green: 0.80, blue: 0.0, alpha: 1)
        case .blue: return NSColor(srgbRed: 0.0, green: 0.48, blue: 1.0, alpha: 1)
        case .green: return NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)
        }
    }

    var swiftUIColor: Color { Color(nsColor: nsColor) }
}

enum CaptureStrokeWidth: CGFloat, CaseIterable, Identifiable {
    case thin = 2.0
    case medium = 3.5
    case thick = 6.0

    var id: CGFloat { rawValue }

    var dotDiameter: CGFloat {
        switch self {
        case .thin: return 5
        case .medium: return 8
        case .thick: return 11
        }
    }

    var mosaicBrushWidth: CGFloat {
        switch self {
        case .thin: return 16
        case .medium: return 26
        case .thick: return 38
        }
    }
}

struct MosaicStroke {
    var points: [CGPoint]
    var brushWidth: CGFloat
}

enum CaptureAnnotation {
    case rectangle(rect: CGRect, color: CaptureColor, lineWidth: CGFloat)
    case arrow(start: CGPoint, end: CGPoint, color: CaptureColor, lineWidth: CGFloat)
    case mosaic(MosaicStroke)
}

@MainActor
final class CaptureToolbarState: ObservableObject {
    let mode: CaptureOverlayMode
    @Published var activeTool: CaptureTool? = nil
    @Published var aspectRatio: CaptureAspectRatio = .free
    @Published var color: CaptureColor = .red
    @Published var strokeWidth: CaptureStrokeWidth = .medium
    @Published var canUndo = false
    @Published var recordSystemAudio = true
    @Published var recordMicrophone = false
    @Published var isVertical = false

    init(mode: CaptureOverlayMode) {
        self.mode = mode
    }
}

@MainActor
final class CaptureOverlayWindow: NSWindow {
    let captureScreen: NSScreen
    private let mode: CaptureOverlayMode
    private let canvas: CaptureCanvasView
    private let onCancel: () -> Void

    init(mode: CaptureOverlayMode,
         snapshot: CaptureEngine.ScreenSnapshot,
         windowTargets: [CaptureWindowTarget],
         onActivate: @escaping (CaptureOverlayWindow) -> Void,
         onComplete: @escaping (CGImage, CGRect, Bool) -> Void,
         onStartRecording: @escaping (NSScreen, CGRect, Bool, Bool, NSImage?) -> Void,
         onCancel: @escaping () -> Void) {
        self.captureScreen = snapshot.screen
        self.mode = mode
        self.onCancel = onCancel
        self.canvas = CaptureCanvasView(mode: mode, snapshot: snapshot, windowTargets: windowTargets)

        super.init(contentRect: snapshot.screen.frame,
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        contentView = canvas

        canvas.onActivate = { [weak self] in
            guard let self else { return }
            onActivate(self)
        }
        canvas.onComplete = onComplete
        canvas.onStartRecording = onStartRecording
        canvas.onCancel = onCancel
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func resetToIdle() {
        canvas.resetToIdle()
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch Int(event.keyCode) {
        case kVK_Escape:
            onCancel()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if mods.isEmpty {
                if mode == .recording {
                    canvas.startRecording()
                } else {
                    canvas.finish(copyOnly: false)
                }
            }
        case kVK_ANSI_Z:
            if mods == .command, mode == .screenshot { canvas.undo() }
        case kVK_ANSI_C:
            if mods == .command, mode == .screenshot {
                canvas.finish(copyOnly: true)
            } else if mods.isEmpty {
                canvas.copyCurrentHexColor()
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }
}

@MainActor
private final class CaptureCanvasView: NSView {
    private enum Phase {
        case hovering
        case draggingNew(start: CGPoint)
        case editing
    }

    private enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private enum EditDrag {
        case moving(startPoint: CGPoint, originalRect: CGRect)
        case resizing(handle: Handle, originalRect: CGRect)
        case drawing(startPoint: CGPoint)
    }

    private let mode: CaptureOverlayMode
    private let snapshot: CaptureEngine.ScreenSnapshot
    private let windowTargets: [CaptureWindowTarget]
    private let toolbarState: CaptureToolbarState
    private let toolbarHost: NSHostingView<CaptureToolbarView>

    private var phase: Phase = .hovering
    private var hoveredWindowRect: CGRect?
    private var lastPointer: CGPoint?
    private var copiedHexFlash: String?
    private var selection: CGRect = .zero
    private var editDrag: EditDrag?
    private var annotations: [CaptureAnnotation] = []
    private var liveAnnotation: CaptureAnnotation?
    private var tracking: NSTrackingArea?
    private var cancellables = Set<AnyCancellable>()
    private var mosaicCursorCache: [Int: NSCursor] = [:]
    private var ratioAnimTimer: Timer?

    /// Cached RGBA pixel buffer of the frozen Retina screen for fast mosaic & magnifier sampling.
    private let pixelData: [UInt8]
    private let pixelWidth: Int
    private let pixelHeight: Int

    var onActivate: () -> Void = {}
    var onComplete: (CGImage, CGRect, Bool) -> Void = { _, _, _ in }
    var onStartRecording: (NSScreen, CGRect, Bool, Bool, NSImage?) -> Void = { _, _, _, _, _ in }
    var onCancel: () -> Void = {}

    init(mode: CaptureOverlayMode, snapshot: CaptureEngine.ScreenSnapshot, windowTargets: [CaptureWindowTarget]) {
        self.mode = mode
        self.snapshot = snapshot
        self.windowTargets = windowTargets
        self.toolbarState = CaptureToolbarState(mode: mode)

        // Decode source CGImage once into RGBA bytes for instant mosaic sampling.
        let w = snapshot.image.width
        let h = snapshot.image.height
        self.pixelWidth = w
        self.pixelHeight = h
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        if let cs = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8,
                               bytesPerRow: w * 4, space: cs,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.draw(snapshot.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        self.pixelData = bytes

        self.toolbarHost = NSHostingView(rootView: CaptureToolbarView(
            state: toolbarState,
            onUndo: {},
            onCancel: {},
            onCopy: {},
            onDone: {},
            onStartRecording: {},
            onSelectAspectRatio: { _ in }
        ))
        super.init(frame: NSRect(origin: .zero, size: snapshot.screen.frame.size))
        wantsLayer = true

        toolbarHost.rootView = CaptureToolbarView(
            state: toolbarState,
            onUndo: { [weak self] in self?.undo() },
            onCancel: { [weak self] in self?.onCancel() },
            onCopy: { [weak self] in self?.finish(copyOnly: true) },
            onDone: { [weak self] in self?.finish(copyOnly: false) },
            onStartRecording: { [weak self] in self?.startRecording() },
            onSelectAspectRatio: { [weak self] ratio in self?.applyAspectRatio(ratio) }
        )
        toolbarHost.isHidden = true
        addSubview(toolbarHost)

        toolbarState.$activeTool
            .combineLatest(toolbarState.$strokeWidth)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                self?.refreshCursorForCurrentPointer()
            }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    func resetToIdle() {
        cancelRatioAnimation()
        phase = .hovering
        hoveredWindowRect = nil
        selection = .zero
        editDrag = nil
        annotations.removeAll()
        liveAnnotation = nil
        toolbarState.activeTool = nil
        toolbarState.aspectRatio = .free
        toolbarState.isVertical = false
        toolbarState.canUndo = false
        toolbarHost.isHidden = true
        needsDisplay = true
    }

    private func cancelRatioAnimation() {
        ratioAnimTimer?.invalidate()
        ratioAnimTimer = nil
    }

    func applyAspectRatio(_ nextRatio: CaptureAspectRatio) {
        cancelRatioAnimation()
        let target: CaptureAspectRatio = (nextRatio != .free && toolbarState.aspectRatio == nextRatio) ? .free : nextRatio
        toolbarState.aspectRatio = target
        guard case .editing = phase, selection.width >= 4, selection.height >= 4 else { return }
        guard let r = target.ratio else {
            positionToolbar(allowShrink: true)
            needsDisplay = true
            return
        }

        let startRect = selection
        let cx = startRect.midX
        let cy = startRect.midY
        let area = max(startRect.width * startRect.height, 40 * 40)
        var w = sqrt(area * r)
        var h = w / r
        if w < 24 { w = 24; h = w / r }
        if h < 24 { h = 24; w = h * r }
        let fitScale = min(1.0, min(bounds.width / w, bounds.height / h))
        w *= fitScale
        h *= fitScale
        let x = min(max(0, cx - w / 2), bounds.width - w)
        let y = min(max(0, cy - h / 2), bounds.height - h)
        let endRect = CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            selection = endRect
            positionToolbar(allowShrink: true)
            needsDisplay = true
            return
        }

        let duration: TimeInterval = 0.22
        let startTime = ProcessInfo.processInfo.systemUptime
        ratioAnimTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - startTime
                let progress = min(1.0, max(0.0, elapsed / duration))
                // Smooth critically-damped ease-out curve
                let eased = 1.0 - pow(1.0 - progress, 3.0)
                let t = CGFloat(eased)
                self.selection = CGRect(
                    x: startRect.minX + (endRect.minX - startRect.minX) * t,
                    y: startRect.minY + (endRect.minY - startRect.minY) * t,
                    width: startRect.width + (endRect.width - startRect.width) * t,
                    height: startRect.height + (endRect.height - startRect.height) * t
                )
                self.positionToolbar(allowShrink: progress >= 1.0)
                self.needsDisplay = true
                if progress >= 1.0 {
                    self.cancelRatioAnimation()
                }
            }
        }
    }

    func undo() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        toolbarState.canUndo = !annotations.isEmpty
        needsDisplay = true
    }

    func finish(copyOnly: Bool) {
        guard mode == .screenshot, case .editing = phase, selection.width >= 2, selection.height >= 2 else { return }
        guard let image = renderFinalImage() else {
            NSSound.beep()
            return
        }
        let screenRect = CGRect(x: snapshot.screen.frame.minX + selection.minX,
                                y: snapshot.screen.frame.minY + selection.minY,
                                width: selection.width,
                                height: selection.height)
        onComplete(image, screenRect, copyOnly)
    }

    func startRecording() {
        guard mode == .recording, case .editing = phase, selection.width >= 16, selection.height >= 16 else { return }
        let screenRect = CGRect(x: snapshot.screen.frame.minX + selection.minX,
                                y: snapshot.screen.frame.minY + selection.minY,
                                width: selection.width,
                                height: selection.height)
        // Crop the frozen Retina snapshot as an instant fallback cover for the Clothesline video card.
        let coverImage: NSImage?
        let scale = snapshot.scale
        let cropRect = CGRect(x: selection.minX * scale,
                              y: (bounds.height - selection.maxY) * scale,
                              width: max(1, (selection.width * scale).rounded()),
                              height: max(1, (selection.height * scale).rounded()))
        if let cg = snapshot.image.cropping(to: cropRect) {
            coverImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        } else {
            coverImage = nil
        }
        onStartRecording(snapshot.screen, screenRect, toolbarState.recordSystemAudio, toolbarState.recordMicrophone, coverImage)
    }

    func copyCurrentHexColor() {
        guard let p = lastPointer, let rgb = samplePixel(at: p) else { return }
        let hex = String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
        SoundFeedback.play("Tink", volume: 0.25)
        copiedHexFlash = hex
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            if self?.copiedHexFlash == hex {
                self?.copiedHexFlash = nil
                self?.needsDisplay = true
            }
        }
    }

    // MARK: - Mouse Events

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        lastPointer = p
        switch phase {
        case .hovering:
            // Pure in-memory hit-test against pre-captured Z-ordered windows & AX container sub-regions
            // (zero live AX raycasts through our own overlay window).
            if let target = windowTargets.first(where: { $0.rect.contains(p) }) {
                let matchingSubs = target.subRects.filter { $0.contains(p) }
                if let smallest = matchingSubs.min(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
                    hoveredWindowRect = smallest
                } else {
                    hoveredWindowRect = target.rect
                }
            } else {
                hoveredWindowRect = nil
            }
            needsDisplay = true
            NSCursor.crosshair.set()
        case .draggingNew:
            needsDisplay = true
            NSCursor.crosshair.set()
        case .editing:
            updateEditingCursor(at: p)
        }
    }

    private func refreshCursorForCurrentPointer() {
        guard case .editing = phase, let p = lastPointer else { return }
        updateEditingCursor(at: p)
    }

    private func updateEditingCursor(at p: CGPoint) {
        if !toolbarHost.isHidden && toolbarHost.frame.contains(p) {
            NSCursor.arrow.set()
            return
        }
        if let handle = handle(at: p) {
            cursor(for: handle).set()
        } else if selection.contains(p) {
            if mode == .screenshot, let tool = toolbarState.activeTool {
                if tool == .mosaic {
                    mosaicBrushCursor(diameter: toolbarState.strokeWidth.mosaicBrushWidth).set()
                } else {
                    NSCursor.crosshair.set()
                }
            } else {
                NSCursor.openHand.set()
            }
        } else {
            NSCursor.arrow.set()
        }
    }

    private func mosaicBrushCursor(diameter: CGFloat) -> NSCursor {
        let key = Int(diameter.rounded())
        if let cached = mosaicCursorCache[key] { return cached }

        let d = CGFloat(key)
        let canvasSize = d + 4
        let image = NSImage(size: NSSize(width: canvasSize, height: canvasSize), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let center = canvasSize / 2
            // Outer 1pt dark ring for visibility on light backgrounds
            let outerRect = CGRect(x: center - d / 2, y: center - d / 2, width: d, height: d)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: outerRect)

            // Inner 1pt white ring for visibility on dark backgrounds
            let innerD = max(2, d - 2.0)
            let innerRect = CGRect(x: center - innerD / 2, y: center - innerD / 2, width: innerD, height: innerD)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: innerRect)
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: canvasSize / 2, y: canvasSize / 2))
        mosaicCursorCache[key] = cursor
        return cursor
    }

    override func mouseDown(with event: NSEvent) {
        cancelRatioAnimation()
        window?.makeKeyAndOrderFront(nil)
        onActivate()
        let p = convert(event.locationInWindow, from: nil)

        switch phase {
        case .hovering:
            phase = .draggingNew(start: p)
            selection = CGRect(origin: p, size: .zero)
            needsDisplay = true

        case .draggingNew:
            break

        case .editing:
            if !toolbarHost.isHidden && toolbarHost.frame.contains(p) { return }
            if event.clickCount == 2, toolbarState.activeTool == nil, selection.contains(p) {
                if mode == .recording {
                    startRecording()
                } else {
                    finish(copyOnly: false)
                }
                return
            }
            if let handle = handle(at: p) {
                editDrag = .resizing(handle: handle, originalRect: selection)
                toolbarHost.isHidden = true
                return
            }
            if selection.contains(p) {
                if mode == .screenshot, let tool = toolbarState.activeTool {
                    editDrag = .drawing(startPoint: p)
                    switch tool {
                    case .rectangle:
                        liveAnnotation = .rectangle(rect: CGRect(origin: p, size: .zero),
                                                    color: toolbarState.color,
                                                    lineWidth: toolbarState.strokeWidth.rawValue)
                    case .arrow:
                        liveAnnotation = .arrow(start: p, end: p,
                                                color: toolbarState.color,
                                                lineWidth: toolbarState.strokeWidth.rawValue)
                    case .mosaic:
                        mosaicBrushCursor(diameter: toolbarState.strokeWidth.mosaicBrushWidth).set()
                        liveAnnotation = .mosaic(MosaicStroke(points: [p],
                                                              brushWidth: toolbarState.strokeWidth.mosaicBrushWidth))
                    }
                    needsDisplay = true
                } else {
                    editDrag = .moving(startPoint: p, originalRect: selection)
                    toolbarHost.isHidden = true
                    NSCursor.closedHand.set()
                }
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = clampedToBounds(convert(event.locationInWindow, from: nil))
        lastPointer = p
        switch phase {
        case .hovering:
            break

        case .draggingNew(let start):
            selection = normalizedRect(from: start, to: p)
            needsDisplay = true

        case .editing:
            guard let editDrag else { return }
            switch editDrag {
            case .moving(let start, let original):
                let dx = p.x - start.x
                let dy = p.y - start.y
                var moved = original.offsetBy(dx: dx, dy: dy)
                moved.origin.x = min(max(0, moved.origin.x), bounds.width - moved.width)
                moved.origin.y = min(max(0, moved.origin.y), bounds.height - moved.height)
                selection = moved
                needsDisplay = true

            case .resizing(let handle, let original):
                selection = resizedRect(from: original, handle: handle, to: p)
                needsDisplay = true

            case .drawing(let start):
                let clamped = clampedToSelection(p)
                guard let tool = toolbarState.activeTool else { return }
                switch tool {
                case .rectangle:
                    liveAnnotation = .rectangle(rect: normalizedRect(from: start, to: clamped),
                                                color: toolbarState.color,
                                                lineWidth: toolbarState.strokeWidth.rawValue)
                case .arrow:
                    liveAnnotation = .arrow(start: start, end: clamped,
                                            color: toolbarState.color,
                                            lineWidth: toolbarState.strokeWidth.rawValue)
                case .mosaic:
                    mosaicBrushCursor(diameter: toolbarState.strokeWidth.mosaicBrushWidth).set()
                    if case .mosaic(var stroke) = liveAnnotation {
                        if let last = stroke.points.last {
                            let dist = hypot(clamped.x - last.x, clamped.y - last.y)
                            let step = max(2.0, stroke.brushWidth * 0.25)
                            if dist >= step {
                                let count = Int(ceil(dist / step))
                                for i in 1...count {
                                    let t = CGFloat(i) / CGFloat(count)
                                    stroke.points.append(CGPoint(x: last.x + (clamped.x - last.x) * t,
                                                                 y: last.y + (clamped.y - last.y) * t))
                                }
                                liveAnnotation = .mosaic(stroke)
                            }
                        }
                    }
                }
                needsDisplay = true
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = clampedToBounds(convert(event.locationInWindow, from: nil))
        switch phase {
        case .hovering:
            break

        case .draggingNew(let start):
            let dragged = hypot(p.x - start.x, p.y - start.y) > 4
            if dragged {
                selection = normalizedRect(from: start, to: p)
            } else if let snapped = hoveredWindowRect {
                selection = snapped
            } else {
                phase = .hovering
                selection = .zero
                needsDisplay = true
                return
            }
            guard selection.width >= 4, selection.height >= 4 else {
                phase = .hovering
                selection = .zero
                needsDisplay = true
                return
            }
            phase = .editing
            positionToolbar()
            needsDisplay = true

        case .editing:
            if let live = liveAnnotation {
                var shouldCommit = true
                switch live {
                case .rectangle(let rect, _, _):
                    shouldCommit = rect.width >= 2 || rect.height >= 2
                case .arrow(let s, let e, _, _):
                    shouldCommit = hypot(e.x - s.x, e.y - s.y) >= 4
                case .mosaic(let stroke):
                    shouldCommit = !stroke.points.isEmpty
                }
                if shouldCommit {
                    annotations.append(live)
                    toolbarState.canUndo = true
                }
                liveAnnotation = nil
            }
            editDrag = nil
            positionToolbar()
            needsDisplay = true
        }
    }

    // MARK: - Toolbar Layout (Strictly External to Selection)

    private func measureToolbar(vertical: Bool) -> CGSize {
        if toolbarState.isVertical != vertical {
            toolbarState.isVertical = vertical
        }
        toolbarHost.layoutSubtreeIfNeeded()
        return toolbarHost.fittingSize
    }

    private func positionToolbar(allowShrink: Bool = true) {
        guard case .editing = phase else {
            toolbarHost.isHidden = true
            return
        }
        let gap: CGFloat = 10
        let margin: CGFloat = 8

        // Priority 1: Horizontal bar directly below selection
        let hSize = measureToolbar(vertical: false)
        let belowY = selection.minY - gap - hSize.height
        if belowY >= margin {
            let x = min(max(margin, selection.maxX - hSize.width), bounds.width - hSize.width - margin)
            toolbarHost.frame = NSRect(x: x.rounded(), y: belowY.rounded(), width: hSize.width, height: hSize.height)
            toolbarHost.isHidden = false
            return
        }

        // Priority 2: Horizontal bar directly above selection
        let aboveY = selection.maxY + gap
        if aboveY + hSize.height <= bounds.height - margin {
            let x = min(max(margin, selection.maxX - hSize.width), bounds.width - hSize.width - margin)
            toolbarHost.frame = NSRect(x: x.rounded(), y: aboveY.rounded(), width: hSize.width, height: hSize.height)
            toolbarHost.isHidden = false
            return
        }

        // Priority 3: Compact vertical bar to the right of selection
        let vSize = measureToolbar(vertical: true)
        let rightX = selection.maxX + gap
        if rightX + vSize.width <= bounds.width - margin {
            let y = min(max(margin, selection.maxY - vSize.height), bounds.height - vSize.height - margin)
            toolbarHost.frame = NSRect(x: rightX.rounded(), y: y.rounded(), width: vSize.width, height: vSize.height)
            toolbarHost.isHidden = false
            return
        }

        // Priority 4: Compact vertical bar to the left of selection
        let leftX = selection.minX - gap - vSize.width
        if leftX >= margin {
            let y = min(max(margin, selection.maxY - vSize.height), bounds.height - vSize.height - margin)
            toolbarHost.frame = NSRect(x: leftX.rounded(), y: y.rounded(), width: vSize.width, height: vSize.height)
            toolbarHost.isHidden = false
            return
        }

        // Priority 5: Full-screen / edge-to-edge extreme fallback — shrink selection bottom edge upward
        // so the horizontal toolbar ALWAYS sits strictly outside the selection rect.
        let fallbackSize = measureToolbar(vertical: false)
        let reservedBottom = fallbackSize.height + 16
        if allowShrink && selection.minY < reservedBottom {
            let newMinY = min(reservedBottom, selection.maxY - 24)
            let newHeight = max(24, selection.maxY - newMinY)
            if let r = toolbarState.aspectRatio.ratio {
                let newWidth = min(bounds.width, newHeight * r)
                let newX = min(max(0, selection.midX - newWidth / 2), bounds.width - newWidth)
                selection = CGRect(x: newX.rounded(), y: newMinY.rounded(), width: newWidth.rounded(), height: newHeight.rounded())
            } else {
                selection = CGRect(x: selection.minX, y: newMinY.rounded(), width: selection.width, height: newHeight.rounded())
            }
            needsDisplay = true
        }
        let finalY = max(margin, selection.minY - gap - fallbackSize.height)
        let finalX = min(max(margin, selection.maxX - fallbackSize.width), bounds.width - fallbackSize.width - margin)
        toolbarHost.frame = NSRect(x: finalX.rounded(), y: finalY.rounded(), width: fallbackSize.width, height: fallbackSize.height)
        toolbarHost.isHidden = false
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Frozen Retina screen image
        ctx.draw(snapshot.image, in: bounds)

        let activeRect: CGRect?
        switch phase {
        case .hovering: activeRect = hoveredWindowRect
        case .draggingNew, .editing: activeRect = selection.width > 0 && selection.height > 0 ? selection : nil
        }

        // 2. Dim outside active selection / hovered window
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        if let activeRect {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(activeRect)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        guard let activeRect else {
            if let pointer = lastPointer {
                drawMagnifier(at: pointer, in: ctx)
            }
            return
        }

        // 3. Draw committed & live annotations clipped to selection
        if case .editing = phase {
            ctx.saveGState()
            ctx.clip(to: activeRect)
            for ann in annotations { drawAnnotation(ann, in: ctx, originOffset: .zero, scale: 1) }
            if let live = liveAnnotation { drawAnnotation(live, in: ctx, originOffset: .zero, scale: 1) }
            ctx.restoreGState()
        }

        // 4. Selection border (crisp 2pt stroke with 100% transparent interior preserving original screen colors)
        ctx.saveGState()
        if case .hovering = phase {
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(2.0)
            ctx.stroke(activeRect.insetBy(dx: 1.0, dy: 1.0))
        } else {
            let borderColor: NSColor = (mode == .recording) ? .systemRed : .controlAccentColor
            ctx.setStrokeColor(borderColor.cgColor)
            ctx.setLineWidth(2.0)
            ctx.stroke(activeRect.insetBy(dx: 1.0, dy: 1.0))
        }
        ctx.restoreGState()

        // 5. 8 resize handles in edit phase
        if case .editing = phase {
            for handle in Handle.allCases {
                let pt = handlePoint(for: handle, in: activeRect)
                let handleRect = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: handleRect)
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: handleRect)
            }
        }

        // 6. Dimension pill (e.g. 1280 × 800)
        drawSizeBadge(for: activeRect, in: ctx)

        // 7. Real-time pixel magnifier when positioning, dragging new selection, or resizing handles
        let showMagnifier: Bool
        switch phase {
        case .hovering, .draggingNew:
            showMagnifier = true
        case .editing:
            if case .resizing = editDrag { showMagnifier = true } else { showMagnifier = false }
        }
        if showMagnifier, let pointer = lastPointer {
            drawMagnifier(at: pointer, in: ctx)
        }
    }

    private func samplePixel(at point: CGPoint) -> (r: Int, g: Int, b: Int)? {
        let s = snapshot.scale
        let px = max(0, min(pixelWidth - 1, Int((point.x * s).rounded(.down))))
        let py = max(0, min(pixelHeight - 1, Int(((bounds.height - point.y) * s).rounded(.down))))
        let offset = (py * pixelWidth + px) * 4
        guard offset + 2 < pixelData.count else { return nil }
        return (Int(pixelData[offset]), Int(pixelData[offset + 1]), Int(pixelData[offset + 2]))
    }

    private func drawMagnifier(at pointer: CGPoint, in ctx: CGContext) {
        let cardW: CGFloat = 122
        let previewH: CGFloat = 94
        let infoH: CGFloat = 46
        let cardH = previewH + infoH
        let margin: CGFloat = 18

        var x = pointer.x + margin
        var y = pointer.y - margin - cardH
        if x + cardW > bounds.width - 8 { x = pointer.x - margin - cardW }
        if y < 8 { y = pointer.y + margin }
        x = min(max(8, x), bounds.width - cardW - 8)
        y = min(max(8, y), bounds.height - cardH - 8)

        let cardRect = CGRect(x: x.rounded(), y: y.rounded(), width: cardW, height: cardH)
        let previewRect = CGRect(x: cardRect.minX, y: cardRect.minY + infoH, width: cardW, height: previewH)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 10, cornerHeight: 10, transform: nil)

        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        // Dark info backdrop
        ctx.setFillColor(NSColor(white: 0.11, alpha: 0.90).cgColor)
        ctx.fill(cardRect)

        // Zoomed pixel grid (nearest-neighbor)
        let zoom: CGFloat = 8
        let srcW = previewRect.width / zoom
        let srcH = previewRect.height / zoom
        let centerPX = pointer.x * snapshot.scale
        let centerPY = (bounds.height - pointer.y) * snapshot.scale
        let cropRect = CGRect(x: centerPX - srcW / 2, y: centerPY - srcH / 2, width: srcW, height: srcH)
        if let zoomed = snapshot.image.cropping(to: cropRect) {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(zoomed, in: previewRect)
            ctx.restoreGState()
        }

        // Crosshair over center pixel
        ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: previewRect.midX, y: previewRect.minY))
        ctx.addLine(to: CGPoint(x: previewRect.midX, y: previewRect.maxY))
        ctx.move(to: CGPoint(x: previewRect.minX, y: previewRect.midY))
        ctx.addLine(to: CGPoint(x: previewRect.maxX, y: previewRect.midY))
        ctx.strokePath()
        ctx.stroke(CGRect(x: previewRect.midX - zoom / 2, y: previewRect.midY - zoom / 2, width: zoom, height: zoom))

        // Info text: coordinates / size & HEX color
        let pxX = Int((pointer.x * snapshot.scale).rounded())
        let pxY = Int(((bounds.height - pointer.y) * snapshot.scale).rounded())
        let line1: String
        if selection.width > 1 && selection.height > 1 {
            line1 = "\(Int((selection.width * snapshot.scale).rounded())) × \(Int((selection.height * snapshot.scale).rounded()))"
        } else {
            line1 = "POS (\(pxX), \(pxY))"
        }
        let rgb = samplePixel(at: pointer) ?? (0, 0, 0)
        let hex = String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
        let line2 = copiedHexFlash != nil ? L("Copied") + " " + hex : hex + "  [C]"

        let attrs1: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.78),
        ]
        let attrs2: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        (line1 as NSString).draw(at: NSPoint(x: cardRect.minX + 8, y: cardRect.minY + 25), withAttributes: attrs1)

        // Swatch box
        let swatch = CGRect(x: cardRect.minX + 8, y: cardRect.minY + 8, width: 10, height: 10)
        ctx.setFillColor(CGColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1))
        ctx.fill(swatch)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.5)
        ctx.stroke(swatch)
        (line2 as NSString).draw(at: NSPoint(x: cardRect.minX + 23, y: cardRect.minY + 6), withAttributes: attrs2)
        ctx.restoreGState()

        // Outer crisp border
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.25).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(cardPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawSizeBadge(for rect: CGRect, in ctx: CGContext) {
        let w = Int((rect.width * snapshot.scale).rounded())
        let h = Int((rect.height * snapshot.scale).rounded())
        let text: String
        if case .editing = phase, let badge = toolbarState.aspectRatio.badgeLabel {
            text = "\(w) × \(h) · \(badge)"
        } else {
            text = "\(w) × \(h)"
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padH: CGFloat = 8, padV: CGFloat = 3
        let pillW = textSize.width + padH * 2
        let pillH = textSize.height + padV * 2
        var x = rect.minX
        var y = rect.maxY + 6
        if y + pillH > bounds.height - 6 {
            y = rect.maxY - pillH - 6
            x = rect.minX + 6
        }
        x = min(max(6, x), bounds.width - pillW - 6)
        let pill = CGRect(x: x, y: y, width: pillW, height: pillH)
        let path = CGPath(roundedRect: pill, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
        (text as NSString).draw(at: NSPoint(x: pill.minX + padH, y: pill.minY + padV), withAttributes: attrs)
    }

    private func drawAnnotation(_ ann: CaptureAnnotation, in ctx: CGContext, originOffset: CGPoint, scale: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch ann {
        case .rectangle(let rect, let color, let width):
            let r = CGRect(x: (rect.minX - originOffset.x) * scale,
                           y: (rect.minY - originOffset.y) * scale,
                           width: rect.width * scale,
                           height: rect.height * scale)
            ctx.setStrokeColor(color.nsColor.cgColor)
            ctx.setLineWidth(width * scale)
            ctx.setLineJoin(.round)
            ctx.stroke(r)

        case .arrow(let start, let end, let color, let width):
            let p1 = CGPoint(x: (start.x - originOffset.x) * scale, y: (start.y - originOffset.y) * scale)
            let p2 = CGPoint(x: (end.x - originOffset.x) * scale, y: (end.y - originOffset.y) * scale)
            let dx = p2.x - p1.x, dy = p2.y - p1.y
            let length = hypot(dx, dy)
            guard length > 2 else { return }
            let angle = atan2(dy, dx)
            let headLength = max(12 * scale, width * 4.2 * scale)
            let headWidth = headLength * 0.72
            let shaftEnd = CGPoint(x: p2.x - cos(angle) * headLength * 0.78,
                                   y: p2.y - sin(angle) * headLength * 0.78)

            ctx.setStrokeColor(color.nsColor.cgColor)
            ctx.setLineWidth(width * scale)
            ctx.setLineCap(.round)
            ctx.move(to: p1)
            ctx.addLine(to: shaftEnd)
            ctx.strokePath()

            let left = CGPoint(x: p2.x - headLength * cos(angle) + (headWidth / 2) * sin(angle),
                               y: p2.y - headLength * sin(angle) - (headWidth / 2) * cos(angle))
            let right = CGPoint(x: p2.x - headLength * cos(angle) - (headWidth / 2) * sin(angle),
                                y: p2.y - headLength * sin(angle) + (headWidth / 2) * cos(angle))
            ctx.setFillColor(color.nsColor.cgColor)
            ctx.move(to: p2)
            ctx.addLine(to: left)
            ctx.addLine(to: right)
            ctx.closePath()
            ctx.fillPath()

        case .mosaic(let stroke):
            let gridSize: CGFloat = 10
            let radius = stroke.brushWidth * 0.5
            var drawnCells = Set<Int>()
            for pt in stroke.points {
                let minCol = Int(floor((pt.x - radius) / gridSize))
                let maxCol = Int(floor((pt.x + radius) / gridSize))
                let minRow = Int(floor((pt.y - radius) / gridSize))
                let maxRow = Int(floor((pt.y + radius) / gridSize))
                for col in minCol...maxCol {
                    for row in minRow...maxRow {
                        let key = (col &+ 10_000) &* 100_000 &+ (row &+ 10_000)
                        let cellX = CGFloat(col) * gridSize
                        let cellY = CGFloat(row) * gridSize
                        let center = CGPoint(x: cellX + gridSize / 2, y: cellY + gridSize / 2)
                        guard hypot(center.x - pt.x, center.y - pt.y) <= radius else { continue }
                        guard drawnCells.insert(key).inserted else { continue }
                        let color = sampleAverageColor(in: CGRect(x: cellX, y: cellY, width: gridSize, height: gridSize))
                        ctx.setFillColor(color)
                        ctx.fill(CGRect(x: (cellX - originOffset.x) * scale,
                                        y: (cellY - originOffset.y) * scale,
                                        width: gridSize * scale + 0.5,
                                        height: gridSize * scale + 0.5))
                    }
                }
            }
        }
    }

    private func sampleAverageColor(in rectInPoints: CGRect) -> CGColor {
        let s = snapshot.scale
        let px0 = max(0, min(pixelWidth - 1, Int((rectInPoints.minX * s).rounded(.down))))
        let px1 = max(px0 + 1, min(pixelWidth, Int((rectInPoints.maxX * s).rounded(.up))))
        // AppKit view Y=0 is bottom; CGImage pixel row 0 is top.
        let topY = bounds.height - rectInPoints.maxY
        let botY = bounds.height - rectInPoints.minY
        let py0 = max(0, min(pixelHeight - 1, Int((topY * s).rounded(.down))))
        let py1 = max(py0 + 1, min(pixelHeight, Int((botY * s).rounded(.up))))

        let step = max(1, (px1 - px0) / 4)
        var r = 0, g = 0, b = 0, count = 0
        var y = py0
        while y < py1 {
            var x = px0
            while x < px1 {
                let offset = (y * pixelWidth + x) * 4
                if offset + 2 < pixelData.count {
                    r += Int(pixelData[offset])
                    g += Int(pixelData[offset + 1])
                    b += Int(pixelData[offset + 2])
                    count += 1
                }
                x += step
            }
            y += step
        }
        guard count > 0 else { return NSColor.gray.cgColor }
        return CGColor(srgbRed: CGFloat(r) / CGFloat(count * 255),
                       green: CGFloat(g) / CGFloat(count * 255),
                       blue: CGFloat(b) / CGFloat(count * 255),
                       alpha: 1)
    }

    // MARK: - Final Retina Export

    private func renderFinalImage() -> CGImage? {
        let scale = snapshot.scale
        let outW = max(1, Int((selection.width * scale).rounded()))
        let outH = max(1, Int((selection.height * scale).rounded()))
        let cropX = selection.minX * scale
        let cropY = (bounds.height - selection.maxY) * scale
        let cropRect = CGRect(x: cropX, y: cropY, width: CGFloat(outW), height: CGFloat(outH))
        guard let cropped = snapshot.image.cropping(to: cropRect),
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        for ann in annotations {
            drawAnnotation(ann, in: ctx, originOffset: selection.origin, scale: scale)
        }
        return ctx.makeImage()
    }

    // MARK: - Geometry Helpers

    private func handlePoint(for handle: Handle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .top: return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func handle(at point: CGPoint) -> Handle? {
        for h in Handle.allCases {
            let hp = handlePoint(for: h, in: selection)
            if hypot(point.x - hp.x, point.y - hp.y) <= 8 { return h }
        }
        return nil
    }

    private func cursor(for handle: Handle) -> NSCursor {
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .bottomRight, .topRight, .bottomLeft: return .crosshair
        }
    }

    private func resizedRect(from original: CGRect, handle: Handle, to p: CGPoint) -> CGRect {
        guard let r = toolbarState.aspectRatio.ratio else {
            var minX = original.minX, maxX = original.maxX
            var minY = original.minY, maxY = original.maxY
            switch handle {
            case .left: minX = p.x
            case .right: maxX = p.x
            case .top: maxY = p.y
            case .bottom: minY = p.y
            case .topLeft: minX = p.x; maxY = p.y
            case .topRight: maxX = p.x; maxY = p.y
            case .bottomLeft: minX = p.x; minY = p.y
            case .bottomRight: maxX = p.x; minY = p.y
            }
            return normalizedRect(from: CGPoint(x: minX, y: minY), to: CGPoint(x: maxX, y: maxY))
        }

        let minDim: CGFloat = 16
        switch handle {
        case .topRight:
            let ax = original.minX, ay = original.minY
            let maxW = min(bounds.width - ax, (bounds.height - ay) * r)
            let w = min(max(minDim, max(p.x - ax, (p.y - ay) * r)), maxW)
            let h = w / r
            return CGRect(x: ax, y: ay, width: w, height: h)
        case .topLeft:
            let ax = original.maxX, ay = original.minY
            let maxW = min(ax, (bounds.height - ay) * r)
            let w = min(max(minDim, max(ax - p.x, (p.y - ay) * r)), maxW)
            let h = w / r
            return CGRect(x: ax - w, y: ay, width: w, height: h)
        case .bottomRight:
            let ax = original.minX, ay = original.maxY
            let maxW = min(bounds.width - ax, ay * r)
            let w = min(max(minDim, max(p.x - ax, (ay - p.y) * r)), maxW)
            let h = w / r
            return CGRect(x: ax, y: ay - h, width: w, height: h)
        case .bottomLeft:
            let ax = original.maxX, ay = original.maxY
            let maxW = min(ax, ay * r)
            let w = min(max(minDim, max(ax - p.x, (ay - p.y) * r)), maxW)
            let h = w / r
            return CGRect(x: ax - w, y: ay - h, width: w, height: h)
        case .right:
            let ax = original.minX, cy = original.midY
            let maxW = min(bounds.width - ax, bounds.height * r)
            let w = min(max(minDim, p.x - ax), maxW)
            let h = w / r
            let y = min(max(0, cy - h / 2), bounds.height - h)
            return CGRect(x: ax, y: y, width: w, height: h)
        case .left:
            let ax = original.maxX, cy = original.midY
            let maxW = min(ax, bounds.height * r)
            let w = min(max(minDim, ax - p.x), maxW)
            let h = w / r
            let y = min(max(0, cy - h / 2), bounds.height - h)
            return CGRect(x: ax - w, y: y, width: w, height: h)
        case .top:
            let ay = original.minY, cx = original.midX
            let maxH = min(bounds.height - ay, bounds.width / r)
            let h = min(max(minDim, p.y - ay), maxH)
            let w = h * r
            let x = min(max(0, cx - w / 2), bounds.width - w)
            return CGRect(x: x, y: ay, width: w, height: h)
        case .bottom:
            let ay = original.maxY, cx = original.midX
            let maxH = min(ay, bounds.width / r)
            let h = min(max(minDim, ay - p.y), maxH)
            let w = h * r
            let x = min(max(0, cx - w / 2), bounds.width - w)
            return CGRect(x: x, y: ay - h, width: w, height: h)
        }
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func clampedToBounds(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, p.x), bounds.width), y: min(max(0, p.y), bounds.height))
    }

    private func clampedToSelection(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(selection.minX, p.x), selection.maxX),
                y: min(max(selection.minY, p.y), selection.maxY))
    }
}

// MARK: - Floating Frosted Toolbar

private struct CaptureToolbarView: View {
    @ObservedObject var state: CaptureToolbarState
    @ObservedObject private var localization = AppLocalization.shared
    let onUndo: () -> Void
    let onCancel: () -> Void
    let onCopy: () -> Void
    let onDone: () -> Void
    let onStartRecording: () -> Void
    let onSelectAspectRatio: (CaptureAspectRatio) -> Void

    var body: some View {
        let _ = localization.revision
        Group {
            if state.isVertical {
                HStack(alignment: .top, spacing: 6) {
                    verticalAspectRatioBar
                    if state.mode == .recording {
                        verticalRecordingBar
                    } else {
                        verticalScreenshotBar
                    }
                }
            } else {
                VStack(alignment: .trailing, spacing: 6) {
                    aspectRatioBar
                    if state.mode == .recording {
                        recordingBar
                    } else {
                        screenshotBar
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var verticalAspectRatioBar: some View {
        VStack(spacing: 4) {
            ForEach(CaptureAspectRatio.allCases) { preset in
                let selected = state.aspectRatio == preset
                Button {
                    onSelectAspectRatio(preset)
                } label: {
                    Text(preset.label)
                        .font(.system(size: 10.5, weight: selected ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(selected ? Color.white : Color.white.opacity(0.78))
                        .frame(minWidth: 36)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(selected ? Color.accentColor : Color.clear))
                }
                .buttonStyle(.plain)
                .help(preset == .free ? L("Free aspect ratio") : preset.label)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.20), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    private var verticalRecordingBar: some View {
        VStack(spacing: 6) {
            Button { state.recordSystemAudio.toggle() } label: {
                Image(systemName: state.recordSystemAudio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state.recordSystemAudio ? Color.white : Color.secondary)
                    .frame(width: 30, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(state.recordSystemAudio ? Color.white.opacity(0.16) : Color.clear))
            }
            .buttonStyle(.plain)
            .help(L("System Audio"))

            Button { state.recordMicrophone.toggle() } label: {
                Image(systemName: state.recordMicrophone ? "mic.fill" : "mic.slash.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state.recordMicrophone ? Color.white : Color.secondary)
                    .frame(width: 30, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(state.recordMicrophone ? Color.white.opacity(0.16) : Color.clear))
            }
            .buttonStyle(.plain)
            .help(L("Microphone"))

            Divider().frame(width: 20)

            actionButton(symbol: "xmark", help: L("Cancel"), enabled: true, action: onCancel)

            Button(action: onStartRecording) {
                Circle()
                    .fill(Color.white)
                    .frame(width: 9, height: 9)
                    .frame(width: 30, height: 30)
                    .background(Color(nsColor: .systemRed), in: Circle())
            }
            .buttonStyle(.plain)
            .help(L("Start Recording"))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
    }

    private var verticalScreenshotBar: some View {
        VStack(spacing: 4) {
            pointerButton
            toolButton(.rectangle, symbol: "rectangle", help: L("Rectangle"))
            toolButton(.arrow, symbol: "arrow.up.right", help: L("Arrow"))
            toolButton(.mosaic, symbol: "square.grid.3x3.fill", help: L("Mosaic"))

            Divider().frame(width: 20).padding(.vertical, 2)

            actionButton(symbol: "arrow.uturn.backward", help: L("Undo"), enabled: state.canUndo, action: onUndo)
            actionButton(symbol: "xmark", help: L("Cancel"), enabled: true, action: onCancel)
            actionButton(symbol: "doc.on.doc", help: L("Copy"), enabled: true, action: onCopy)

            Button(action: onDone) {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 28)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L("Finish capture"))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
    }

    private var aspectRatioBar: some View {
        HStack(spacing: 4) {
            ForEach(CaptureAspectRatio.allCases) { preset in
                let selected = state.aspectRatio == preset
                Button {
                    onSelectAspectRatio(preset)
                } label: {
                    Text(preset.label)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(selected ? Color.white : Color.white.opacity(0.78))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule().fill(selected ? Color.accentColor : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(preset == .free ? L("Free aspect ratio") : preset.label)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    private var recordingBar: some View {
        HStack(spacing: 6) {
            togglePill(
                isOn: $state.recordSystemAudio,
                onSymbol: "speaker.wave.2.fill",
                offSymbol: "speaker.slash.fill",
                label: L("System Audio")
            )
            togglePill(
                isOn: $state.recordMicrophone,
                onSymbol: "mic.fill",
                offSymbol: "mic.slash.fill",
                label: L("Microphone")
            )

            Divider().frame(height: 18).padding(.horizontal, 2)

            actionButton(symbol: "xmark", help: L("Cancel"), enabled: true, action: onCancel)

            Button(action: onStartRecording) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                    Text(L("Start Recording"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(nsColor: .systemRed), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(L("Start Recording"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
    }

    private func togglePill(isOn: Binding<Bool>, onSymbol: String, offSymbol: String, label: String) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn.wrappedValue ? onSymbol : offSymbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(isOn.wrappedValue ? Color.white : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOn.wrappedValue ? Color.white.opacity(0.16) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private var screenshotBar: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 4) {
                pointerButton
                toolButton(.rectangle, symbol: "rectangle", help: L("Rectangle"))
                toolButton(.arrow, symbol: "arrow.up.right", help: L("Arrow"))
                toolButton(.mosaic, symbol: "square.grid.3x3.fill", help: L("Mosaic"))

                Divider().frame(height: 18).padding(.horizontal, 4)

                actionButton(symbol: "arrow.uturn.backward", help: L("Undo"), enabled: state.canUndo, action: onUndo)
                actionButton(symbol: "xmark", help: L("Cancel"), enabled: true, action: onCancel)
                actionButton(symbol: "doc.on.doc", help: L("Copy"), enabled: true, action: onCopy)

                Button(action: onDone) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                        Text(L("Done"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .help(L("Finish capture"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.32), radius: 12, y: 4)

            if let active = state.activeTool {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(CaptureStrokeWidth.allCases) { w in
                            Button {
                                state.strokeWidth = w
                            } label: {
                                Circle()
                                    .fill(state.strokeWidth == w ? Color.accentColor : Color.white.opacity(0.75))
                                    .frame(width: w.dotDiameter, height: w.dotDiameter)
                                    .frame(width: 20, height: 20)
                                    .background(
                                        Circle().fill(state.strokeWidth == w ? Color.white.opacity(0.18) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if active != .mosaic {
                        Divider().frame(height: 14)
                        HStack(spacing: 6) {
                            ForEach(CaptureColor.allCases) { c in
                                Button {
                                    state.color = c
                                } label: {
                                    Circle()
                                        .fill(c.swiftUIColor)
                                        .frame(width: 14, height: 14)
                                        .overlay(
                                            Circle().strokeBorder(.white, lineWidth: state.color == c ? 2 : 0.6)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            }
        }
    }

    private var pointerButton: some View {
        let selected = state.activeTool == nil
        return Button {
            state.activeTool = nil
        } label: {
            Image(systemName: "cursorarrow")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? Color.accentColor.opacity(0.22) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(L("Move / Adjust Selection"))
    }

    private func toolButton(_ tool: CaptureTool, symbol: String, help: String) -> some View {
        let selected = state.activeTool == tool
        return Button {
            state.activeTool = selected ? nil : tool
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? Color.accentColor.opacity(0.22) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func actionButton(symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.45))
                .frame(width: 28, height: 26)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}
