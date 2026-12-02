import SwiftUI

/// One photo with its clothespin. All the charm lives here: it drops onto
/// the line, swings, sways with the breeze and falls when you pull it off.
struct PeggedView: View {
    let item: Pegged
    @ObservedObject var line: Line
    @ObservedObject private var localization = AppLocalization.shared

    @State private var swing: Double = 0
    @State private var arrived = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var copied: Bool { line.copiedIDs.contains(item.id) }
    private var selected: Bool { line.selectedIDs.contains(item.id) }
    private var dragging: Bool { line.draggingID == item.id }

    private var pressed: Bool { line.pressedID == item.id }

    var body: some View {
        let _ = localization.revision
        VStack(spacing: -12) {
            Clothespin(pinned: item.kept)
                .zIndex(1)
            // Held in your hand: a faded trace of it waits on its clip.
            card
                .saturation(item.held ? 0 : 1)
                .opacity(item.held ? 0.3 : 1)
                .animation(.easeOut(duration: 0.25), value: item.held)
        }
        .rotationEffect(.degrees(swing + item.tilt), anchor: .top)
        .offset(y: arrived ? 0 : -46)
        // The fall itself is drawn over the whole screen by CaptureFlight, so
        // the card here just steps aside at once.
        .opacity(item.falling || item.flying ? 0 : (arrived ? 1 : 0))
        .transaction { t in if item.falling { t.animation = nil } }
        .animation(.easeOut(duration: 0.16), value: item.flying)
        .onDisappear { hovering = false }
        .onAppear(perform: arrive)
        .onChange(of: item.flying) { was, now in if was && !now { land() } }
        .onChange(of: line.gust) { _, _ in breeze() }
        .onChange(of: copied) { _, isCopied in if isCopied { nudge(3) } }
    }

    /// The photo fits inside the card area keeping its proportions, so the
    /// The photo's true aspectFit dimensions inside the card.
    static func imageSize(for size: CGSize) -> CGSize {
        let maxW = Layout.cardWidth - 14, maxH = Layout.photoMaxHeight
        guard size.width > 0, size.height > 0 else { return CGSize(width: maxW, height: maxH) }
        let scale = min(maxW / size.width, maxH / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// The inner content box of the card, clamped to at least 56×56pt (64×64pt
    /// with the glass frame) so flat or narrow captures stay balanced.
    static func photoSize(for size: CGSize) -> CGSize {
        let fitted = imageSize(for: size)
        return CGSize(width: max(56, fitted.width), height: max(56, fitted.height))
    }

    /// The card around the photo: the photo plus the glass inset.
    static func cardSize(for size: CGSize) -> CGSize {
        let p = photoSize(for: size)
        return CGSize(width: p.width + Frame.inset * 2, height: p.height + Frame.inset * 2)
    }

    /// Where the cross sits in a card of this size, as it is drawn: this far
    /// in from the card's top-left corner. The card hangs in a view that is
    /// not flipped, so its own coordinates put the top at its max Y. GrabView
    /// draws the cross there; these numbers are its geometry.
    static func crossFrame(inCardOf size: CGSize) -> CGRect {
        let card = cardSize(for: size)
        return CGRect(x: GrabView.crossInset,
                      y: card.height - GrabView.crossInset - GrabView.crossDiameter,
                      width: GrabView.crossDiameter, height: GrabView.crossDiameter)
    }

    /// Distance from the top of the hanging view (the clip) to the card.
    static let cardOffsetBelowTop: CGFloat = 26 - 12


    private var photoSize: CGSize { Self.photoSize(for: item.thumb.size) }
    private var imageSize: CGSize { Self.imageSize(for: item.thumb.size) }

    private var card: some View {
        ZStack {
            ZStack {
                Color.black.opacity(0.06)
                Image(nsImage: item.thumb).resizable().interpolation(.high)
                    .frame(width: imageSize.width, height: imageSize.height)
            }
            .frame(width: photoSize.width, height: photoSize.height)
                // Concentric corners: the photo's radius is the frame's minus the
                // inset, the way macOS rounds nested shapes.
                .clipShape(RoundedRectangle(cornerRadius: Frame.radius - Frame.inset, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Frame.radius - Frame.inset, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                )
                .overlay(alignment: .bottomLeading) {
                    // A recording says so with a play button over its first frame.
                    if item.isRecording {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: 20, height: 20)
                            .glassFrame(circle: true)
                            .padding(5)
                            .allowsHitTesting(false)
                    }
                }
                .padding(Frame.inset)
                .glassFrame(cornerRadius: Frame.radius)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: Frame.radius, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .font(.system(size: 17, weight: .semibold))
                            .padding(5)
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(hovering ? 0.26 : 0.18), radius: hovering ? 14 : 10, y: hovering ? 8 : 5)
                // Holding presses the photo in slowly, so a long press feels like
                // it is building up to something.
                .scaleEffect(pressed ? 0.95 : 1, anchor: .top)
                .animation(pressed ? .easeInOut(duration: 0.45) : .spring(response: 0.3, dampingFraction: 0.6), value: pressed)
                .opacity(dragging ? 0.45 : 1)

            GrabArea(item: item, line: line, onHover: { hovering = $0 })
        }
        .frame(width: photoSize.width + Frame.inset * 2, height: photoSize.height + Frame.inset * 2)
        // The corner cross is drawn by GrabView as a button of its own, above
        // the drag responder, at the place crossFrame gives.
        .contentShape(Rectangle())
        .accessibilityAction(named: Text(L(line.isInInbox(item.id) ? "Move to Trash" : "Take down"))) { line.removeFromCorner(item.id) }
            .overlay(alignment: .bottom) {
                if copied {
                    Label(L("Copied"), systemImage: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        // Wider than a narrow card rather than broken over several lines.
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassFrame(capsule: true)
                        .offset(y: 16)
                        .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: hovering)
            .animation(.easeOut(duration: 0.2), value: copied)
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: HitRectsKey.self,
                                           value: item.falling ? [:] : [item.id: g.frame(in: .global)])
                }
            )
    }

    private func arrive() {
        // A capture that flew in is already in place; the flight did the arriving.
        if item.flying || reduceMotion {
            arrived = true
            return
        }
        swing = 16
        withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { arrived = true }
        withAnimation(.interpolatingSpring(stiffness: 46, damping: 2.6)) { swing = 0 }
    }

    /// Landing after the flight: no jump, just a small sway from rest.
    private func land() {
        nudge(2.2)
    }

    private func breeze() {
        guard !reduceMotion else { return }
        let delay = Double.random(in: 0...0.35)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard line.revealed else { return }
            nudge(Double.random(in: 1.6...3.4))
        }
    }

    private func nudge(_ degrees: Double) {
        guard line.revealed, !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.3)) { swing = degrees }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            withAnimation(.interpolatingSpring(stiffness: 38, damping: 2.4)) { swing = 0 }
        }
    }
}

enum Frame {
    static let radius: CGFloat = 16
    static let inset: CGFloat = 4
}

extension View {
    /// A crisp glass: the system's blurred material with a thin specular
    /// edge, lit from above. No refraction, so the background stays sharp
    /// around the frame instead of bending like gel.
    func glassFrame(cornerRadius: CGFloat = 0, circle: Bool = false, capsule: Bool = false) -> some View {
        let shape: AnyShape = circle ? AnyShape(Circle())
            : capsule ? AnyShape(Capsule())
            : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        return background(.ultraThinMaterial, in: shape)
            .overlay(
                shape.stroke(
                    LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.12)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75)
            )
            .overlay(shape.stroke(Color.black.opacity(0.10), lineWidth: 0.5).padding(-0.5))
    }
}

/// A minimal aluminium clip: a brushed metal pill with a slot where it
/// grips the line, and a soft shadow so it reads on any background.
struct Clothespin: View {
    /// Silver for what comes and goes, space grey for what you pinned, the
    /// way Macs come in both: what stays on the line reads at a glance.
    var pinned = false

    private let metal = LinearGradient(
        stops: [
            .init(color: Color(white: 0.70), location: 0),
            .init(color: Color(white: 0.93), location: 0.35),
            .init(color: Color(white: 0.82), location: 0.65),
            .init(color: Color(white: 0.62), location: 1),
        ],
        startPoint: .leading, endPoint: .trailing)

    private let spaceGrey = LinearGradient(
        stops: [
            .init(color: Color(white: 0.30), location: 0),
            .init(color: Color(white: 0.47), location: 0.35),
            .init(color: Color(white: 0.38), location: 0.65),
            .init(color: Color(white: 0.24), location: 1),
        ],
        startPoint: .leading, endPoint: .trailing)

    var body: some View {
        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .fill(pinned ? spaceGrey : metal)
            .frame(width: 9, height: 26)
            .overlay(
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .stroke(LinearGradient(colors: [Color.white.opacity(pinned ? 0.45 : 0.9), Color.black.opacity(0.18)],
                                           startPoint: .top, endPoint: .bottom),
                            lineWidth: 0.6)
            )
            .overlay(alignment: .top) {
                // The slot the line passes through.
                Capsule()
                    .fill(Color.black.opacity(pinned ? 0.55 : 0.32))
                    .frame(width: 5, height: 1.4)
                    .padding(.top, 8.5)
            }
            .shadow(color: .black.opacity(0.30), radius: 2, y: 1.5)
            .allowsHitTesting(false)
    }
}
