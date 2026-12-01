import AppKit
import SwiftUI

/// Apple-native solid silhouette menu bar icons with negative-space cutouts:
/// - `.line`: Solid draped clothesline, solid clip with knockout gap, and solid photo card.
/// - `.notes`: Solid folded-corner note card with knockout staggered text lines.
struct AnimatedStatusIcon: View {
    let channel: StatusChannel
    /// Seconds since pointer entry. Nil draws the resting glyph.
    let elapsed: TimeInterval?

    static func duration(_ channel: StatusChannel) -> Double { channel == .line ? 0.85 : 0.75 }

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            let ink = GraphicsContext.Shading.color(.black)
            if channel == .line {
                clothesline(context, ink)
            } else {
                noteCard(context, ink)
            }
        }
        .accessibilityHidden(true)
    }

    private static let drawCurve = UnitCurve.bezier(startControlPoint: .init(x: 0.16, y: 1),
                                                     endControlPoint: .init(x: 0.3, y: 1))

    private func progress(after delay: Double = 0, over duration: Double) -> Double {
        guard let elapsed else { return 1 }
        return min(1, max(0, (elapsed - delay) / duration))
    }

    // MARK: - Channel A: Solid Clothesline (实心悬垂线 + 实心铝夹 + 实心相片卡)

    private func clothesline(_ context: GraphicsContext, _ ink: GraphicsContext.Shading) {
        // The rope draws itself in from the left, and nothing is drawn at
        // rest before it starts: an empty glyph, not a faint one.
        let ropeAmount = Self.drawCurve.value(at: progress(after: 0, over: 0.35))
        if ropeAmount > 0 {
            context.stroke(
                Self.ropePath.trimmedPath(from: 0, to: ropeAmount),
                with: ink,
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
            )
        }

        // The card swings as it lands, and comes to rest. A frame at or past
        // the end of the animation is the resting one: a damped sine only
        // reaches its rest at infinity, and would draw a frame a pixel off.
        let swayAngle: Double
        if let elapsed, elapsed < Self.duration(.line) {
            let t = min(1, max(0, (elapsed - 0.12) / 0.73))
            swayAngle = sin(t * .pi * 2.5) * exp(-t * 3.2) * 7.5
        } else {
            swayAngle = 0
        }

        context.drawLayer { layer in
            layer.translateBy(x: 12, y: 6.2)
            layer.rotate(by: .degrees(swayAngle))
            layer.translateBy(x: -12, y: -6.2)

            // The clip arrives with the card. Until they do, the layer holds
            // nothing, so the resting frame is only the rope drawing in.
            guard progress(after: 0.35, over: 0.5) > 0 else { return }

            // Solid photo card
            layer.fill(Self.photoCardPath, with: ink)

            // Negative-space separation around the clothespin where it overlaps the card
            layer.blendMode = .destinationOut
            layer.stroke(Self.clothespinPath, with: ink,
                         style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))

            // Solid clothespin + knockout rope slot
            layer.blendMode = .normal
            layer.fill(Self.clothespinPath, with: ink)
            layer.blendMode = .destinationOut
            layer.fill(Self.pinSlotPath, with: ink)
        }
    }

    private static let ropePath = Path { p in
        p.move(to: CGPoint(x: 2.0, y: 5.0))
        p.addQuadCurve(to: CGPoint(x: 22.0, y: 5.0), control: CGPoint(x: 12, y: 7.8))
    }

    private static let clothespinPath = Path { p in
        p.addRoundedRect(in: CGRect(x: 9.7, y: 2.7, width: 4.6, height: 6.8),
                         cornerSize: CGSize(width: 1.5, height: 1.5))
    }

    private static let pinSlotPath = Path { p in
        p.addRoundedRect(in: CGRect(x: 10.9, y: 5.4, width: 2.2, height: 1.1),
                         cornerSize: CGSize(width: 0.55, height: 0.55))
    }

    private static let photoCardPath = Path { p in
        p.addRoundedRect(in: CGRect(x: 4.8, y: 8.6, width: 14.4, height: 11.8),
                         cornerSize: CGSize(width: 2.8, height: 2.8))
    }

    // MARK: - Channel B: Solid Notes (实心折角便签卡 + 负空间镂空文本槽)

    private func noteCard(_ context: GraphicsContext, _ ink: GraphicsContext.Shading) {
        // The card lands with its first line, and nothing is drawn at rest
        // before it starts: an empty glyph, as the clothesline's rope.
        let firstLine = Self.drawCurve.value(at: progress(after: 0.14, over: 0.32))
        guard firstLine > 0 else { return }

        // The card comes to rest at the end of the animation, like the line's.
        let lift: CGFloat
        if let elapsed, elapsed < Self.duration(.notes) {
            let t = min(1, max(0, elapsed / 0.55))
            lift = sin(t * .pi) * 1.1
        } else {
            lift = 0
        }

        context.drawLayer { layer in
            layer.translateBy(x: 0, y: -lift)

            // Solid folded-corner card body
            layer.fill(Self.noteBodyPath, with: ink)

            // Negative-space cutouts for the dog-ear fold crease and staggered text lines
            layer.blendMode = .destinationOut
            layer.stroke(Self.noteFoldCreasePath, with: ink,
                         style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))

            let lineStroke = StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round)
            layer.stroke(
                firstLine == 1 ? Self.noteLine1 : Self.noteLine1.trimmedPath(from: 0, to: firstLine),
                with: ink,
                style: lineStroke
            )

            let line2Amount = Self.drawCurve.value(at: progress(after: 0.28, over: 0.32))
            if line2Amount > 0 {
                layer.stroke(
                    line2Amount == 1 ? Self.noteLine2 : Self.noteLine2.trimmedPath(from: 0, to: line2Amount),
                    with: ink,
                    style: lineStroke
                )
            }
        }
    }

    private static let noteBodyPath = Path { p in
        p.move(to: CGPoint(x: 14.3, y: 3.0))
        p.addLine(to: CGPoint(x: 7.4, y: 3.0))
        p.addRelativeArc(center: CGPoint(x: 7.4, y: 5.6), radius: 2.6, startAngle: .degrees(-90), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: 4.8, y: 18.4))
        p.addRelativeArc(center: CGPoint(x: 7.4, y: 18.4), radius: 2.6, startAngle: .degrees(180), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: 16.6, y: 21.0))
        p.addRelativeArc(center: CGPoint(x: 16.6, y: 18.4), radius: 2.6, startAngle: .degrees(90), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: 19.2, y: 7.9))
        p.closeSubpath()
    }

    private static let noteFoldCreasePath = Path { p in
        p.move(to: CGPoint(x: 14.3, y: 2.8))
        p.addLine(to: CGPoint(x: 14.3, y: 6.4))
        p.addRelativeArc(center: CGPoint(x: 15.8, y: 6.4), radius: 1.5, startAngle: .degrees(180), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: 19.4, y: 7.9))
    }

    private static let noteLine1 = Path { p in
        p.move(to: CGPoint(x: 8.0, y: 12.2))
        p.addLine(to: CGPoint(x: 16.0, y: 12.2))
    }

    private static let noteLine2 = Path { p in
        p.move(to: CGPoint(x: 8.0, y: 16.2))
        p.addLine(to: CGPoint(x: 13.2, y: 16.2))
    }

    /// The glyph as a menu bar template image, 15 points square as the
    /// status item draws it. The snapshot is rasterised at the given scale
    /// and pinned to that size: the menu bar tints a template by its alpha,
    /// whatever pixels it holds, and AppKit scales the picture to the size.
    @MainActor func image(scale: CGFloat) -> NSImage {
        // The drawing fills its 24 pt canvas, and the glyph is drawn inside
        // that: the resting frame has the whole clothesline. It is pinned to
        // the 15 pt frame afterwards.
        let renderer = ImageRenderer(content: frame(width: 24, height: 24))
        renderer.scale = scale
        let image = NSImage(size: NSSize(width: 15, height: 15))
        if let snapshot = renderer.nsImage, let rep = snapshot.representations.first {
            rep.size = image.size
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        image.accessibilityDescription = channel.title
        return image
    }
}

/// Keep AppKit in charge of template contrast, button highlighting and both mouse buttons.
final class StatusIconTrackingView: NSView {
    let channel: StatusChannel
    private weak var button: NSStatusBarButton?
    private var tracking: NSTrackingArea?
    private var timer: Timer?
    private var start: TimeInterval = 0
    var onHoverChanged: ((Bool) -> Void)?

    init(channel: StatusChannel, button: NSStatusBarButton) {
        self.channel = channel
        self.button = button
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        button.addSubview(self)
        setAccessibilityElement(false)
        drawFrame(nil)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        stopAnimating()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        start = ProcessInfo.processInfo.systemUptime
        drawFrame(0)
        let tick = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let elapsed = ProcessInfo.processInfo.systemUptime - self.start
                if elapsed >= AnimatedStatusIcon.duration(self.channel) || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    self.stopAnimating()
                } else {
                    self.drawFrame(elapsed)
                }
            }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        stopAnimating()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        stopAnimating()
    }

    private func stopAnimating() {
        timer?.invalidate()
        timer = nil
        drawFrame(nil)
    }

    private func drawFrame(_ elapsed: Double?) {
        button?.image = AnimatedStatusIcon(channel: channel, elapsed: elapsed)
            .image(scale: window?.backingScaleFactor ?? 2)
    }
}
