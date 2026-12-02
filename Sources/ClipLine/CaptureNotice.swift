import AppKit
import SwiftUI

@MainActor
final class CaptureNotice {
    private let panel: NSPanel
    private let labelView: NSHostingView<AnyView>
    private var timer: DispatchWorkItem?
    private var generation = 0

    init() {
        panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 112, height: 28),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: panel.frame.size))
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 14
        glass.layer?.masksToBounds = true
        let label = NSHostingView(rootView: Self.noticeContent())
        label.frame = panel.contentRect(forFrameRect: panel.frame)
        label.autoresizingMask = [.width, .height]
        glass.addSubview(label)
        panel.contentView = glass
        labelView = label
    }

    private static func noticeContent() -> AnyView {
        AnyView(
            Label(L("Saved to notes"), systemImage: "tray.and.arrow.down")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
        )
    }

    func show(below anchor: CGRect) {
        hide()
        labelView.rootView = Self.noticeContent()
        let bounds = LinePanel.screen(containing: .init(x: anchor.midX, y: anchor.midY))?.visibleFrame
        let x = min(max(anchor.midX - 56, bounds?.minX ?? anchor.minX - 56), (bounds?.maxX ?? anchor.maxX + 56) - 112)
        panel.setFrameOrigin(.init(x: x, y: anchor.minY - 34))
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let ticket = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == ticket else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
                self.panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { if self?.generation == ticket { self?.panel.orderOut(nil) } }
            }
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    func hide() {
        generation += 1
        timer?.cancel()
        panel.orderOut(nil)
    }
}
