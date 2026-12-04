import AppKit
import QuickLookUI
import SwiftUI

struct NotePopoverView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var state: NotePopoverState
    let captureEnabled: () -> Bool
    let onCopy: (ClipboardNote) -> Void
    let onClosePreview: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var accessibilityContrast
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var appAppearance = AppAppearance.shared

    private var palette: NotePalette {
        NotePalette(isDark: colorScheme == .dark)
    }

    private var notes: [ClipboardNote] {
        store.filtered(query: state.query)
    }

    static func preferredHeight(_ notes: [ClipboardNote], expandedID: ClipboardNote.ID?) -> CGFloat {
        if notes.isEmpty { return 164 }
        var height: CGFloat = 58
        for note in notes.prefix(12) {
            height += NoteCard.height(for: note) + 7
            if expandedID == note.id { height += 150 }
        }
        return height
    }

    var body: some View {
        let _ = localization.revision
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if let preview = state.preview {
                    previewContents(preview)
                } else {
                    controls
                    if notes.isEmpty { emptyState } else { history }
                    if let error = state.error {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.error)
                            .accessibilityAddTraits(.updatesFrequently)
                            .padding(.bottom, 8)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background { surface }
            .clipShape(.rect(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18).strokeBorder(
                    LinearGradient(colors: [palette.outerBorderTop(increasedContrast: accessibilityContrast == .increased),
                                            palette.outerBorderBottom],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .scaleEffect(state.isPresented || reduceMotion ? 1 : 0.92, anchor: UnitPoint(x: state.anchorX, y: 0))
            .offset(y: state.isPresented || reduceMotion ? 0 : -8)
            .opacity(state.isPresented ? 1 : 0)
            .animation(reduceMotion ? nil : (state.isPresented
                       ? .spring(response: 0.26, dampingFraction: 0.80) : .easeIn(duration: 0.15)),
                       value: state.isPresented)
        }
        .foregroundStyle(.primary)
        .preferredColorScheme(appAppearance.mode.colorScheme)
        .onChange(of: state.isPresented) { _, shown in searchFocused = shown && state.focusOnOpen }
        .onChange(of: state.focusRequest) { _, _ in
            if state.isPresented && state.preview == nil { searchFocused = true }
        }
        .onChange(of: state.query) { _, _ in
            state.selectedID = nil
            state.expandedID = nil
        }
        .onChange(of: searchFocused) { _, focused in
            if focused { state.selectedID = nil }
        }
    }

    private var surface: some View {
        ZStack {
            if reduceTransparency {
                palette.surface
            } else {
                NoteFrostedBackground()
                LinearGradient(colors: [palette.surface.opacity(0.78), palette.surface.opacity(0.88)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if state.query.isEmpty {
                    Text(L("Search notes"))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryInk)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField("", text: $state.query)
                    .font(.system(size: 13))
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .foregroundStyle(.primary)
                    .tint(palette.accent)
                    .focused($searchFocused)
                    .onSubmit { if let note = notes.first { onCopy(note) } }
                    .accessibilityLabel(L("Search notes"))
            }

            if !state.query.isEmpty {
                Button { state.query = ""; searchFocused = true } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 20, height: 22)
                }
                .buttonStyle(.plain)
                .help(L("Clear search"))
                .accessibilityLabel(L("Clear search"))
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(palette.searchBackground, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(palette.searchBorder, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .frame(height: 34)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var history: some View {
        ScrollViewReader { reader in
            ScrollView {
                Color.clear.frame(height: 0).id("noteListTop")
                LazyVStack(spacing: 7) {
                    ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                        NoteCard(note: note, store: store, state: state, palette: palette,
                                 copy: { onCopy(note) })
                            .id(note.id)
                            .opacity(index < 6 && !reduceMotion && !state.isPresented ? 0 : 1)
                            .offset(y: index < 6 && !reduceMotion && !state.isPresented ? 6 : 0)
                            .animation(index < 6 && !reduceMotion
                                       ? .easeOut(duration: 0.23).delay(state.isPresented ? 0.025 * Double(index) : 0)
                                       : nil, value: state.isPresented)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            .onAppear {
                reader.scrollTo("noteListTop", anchor: .top)
            }
            .onChange(of: state.isPresented) { _, shown in
                if shown { reader.scrollTo("noteListTop", anchor: .top) }
            }
            .onChange(of: notes.first?.id) { _, _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    reader.scrollTo("noteListTop", anchor: .top)
                }
            }
            .onChange(of: notes.first?.capturedAt) { _, _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    reader.scrollTo("noteListTop", anchor: .top)
                }
            }
            .onChange(of: state.selectedID) { _, id in
                if let id {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { reader.scrollTo(id) }
                }
            }
            .onChange(of: state.query) { _, _ in
                reader.scrollTo("noteListTop", anchor: .top)
            }
        }
    }

    private var emptyState: some View {
        let text: String
        if !state.query.isEmpty { text = L("No matching notes") }
        else { text = captureEnabled() ? L("Copied text will appear here") : L("Text capture is off") }

        let symbol = !state.query.isEmpty ? "magnifyingglass" : "clipboard"
        return VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .light))
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(palette.emptyInk(increasedContrast: accessibilityContrast == .increased))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 12)
    }

    private func previewContents(_ note: ClipboardNote) -> some View {
        VStack(spacing: 8) {
            HStack {
                Label(L("Quick Look"), systemImage: "eye")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                LiquidGlassIconView(symbol: "xmark", title: L("Close preview"), diameter: 26, action: onClosePreview)
            }
            if let url = state.previewURL {
                NoteQuickLookView(url: url, text: note.text)
                    .clipShape(.rect(cornerRadius: 9))
            } else {
                ScrollView {
                    Text(note.text)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(palette.inset, in: .rect(cornerRadius: 9))
            }
        }
        .padding(11)
    }
}

private struct NoteCard: View {
    let note: ClipboardNote
    @ObservedObject var store: NoteStore
    @ObservedObject var state: NotePopoverState
    let palette: NotePalette
    let copy: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var selected: Bool { state.selectedID == note.id }
    private var copied: Bool { state.copiedID == note.id }
    private var expanded: Bool { state.expandedID == note.id }

    static func height(for note: ClipboardNote) -> CGFloat {
        if isLong(note.text) { return 105 }
        if note.characterCount > 45 || note.text.contains("\n") || note.kind == .link { return 82 }
        return 64
    }

    private static func isLong(_ text: String) -> Bool {
        text.count > 140 || text.split(separator: "\n", maxSplits: 4, omittingEmptySubsequences: false).count > 4
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Button(action: copy) {
                        HStack(alignment: .top, spacing: 8) {
                            NoteSourceIcon(source: note.source, palette: palette)
                            VStack(alignment: .leading, spacing: 5) {
                                preview
                                metadata
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: Self.height(for: note) - (Self.isLong(note.text) ? 38 : 16),
                               alignment: .topLeading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(L("Copy the entire note"))
                    .accessibilityAction(named: Text(L("Delete note")), delete)

                    if Self.isLong(note.text) {
                        Button { state.expandedID = expanded ? nil : note.id } label: {
                            Label(expanded ? L("Collapse text") : L("Expand full text"),
                                  systemImage: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.accent)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                HStack(spacing: 4) {
                    if let url = note.webURL {
                        LiquidGlassIconView(symbol: "arrow.up.right", title: L("Open link in browser"),
                                            tint: palette.accent, diameter: 22) { NSWorkspace.shared.open(url) }
                    }
                    LiquidGlassIconView(symbol: copied ? "checkmark" : "doc.on.doc",
                                        title: L(copied ? "Copied" : "Copy"), tint: palette.accent,
                                        diameter: 22, selected: copied, action: copy)
                }
            }
            .padding(8)
            .frame(minHeight: Self.height(for: note), alignment: .topLeading)

            if expanded {
                ScrollView {
                    Text(note.text)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 142)
                .background(palette.inset, in: .rect(cornerRadius: 8))
                .padding([.bottom, .horizontal], 8)
                .accessibilityLabel(L("Full note text"))
            }
        }
        .contentShape(.rect(cornerRadius: 12))
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(palette.card(emphasized: hovering || selected))
                .allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(copied || selected ? palette.accent.opacity(0.86) : palette.edge.opacity(hovering ? 0.24 : 0.13),
                              lineWidth: copied || selected ? 1 : 0.5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if copied {
                Label(L("Copied"), systemImage: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.copyInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(palette.accent, in: Capsule())
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .scaleEffect(copied && !reduceMotion ? 0.982 : 1)
        .offset(y: hovering && !reduceMotion ? -1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: hovering)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.80), value: copied)
        .onHover { inside in
            hovering = inside
            if inside { state.hoveredID = note.id }
            else if state.hoveredID == note.id { state.hoveredID = nil }
        }
        .onDisappear { if state.hoveredID == note.id { state.hoveredID = nil } }
        .contextMenu {
            Button(L("Copy"), action: copy)
            Button(L("Delete note"), role: .destructive, action: delete)
        }
    }

    @ViewBuilder private var preview: some View {
        if let domain = note.webURL?.host {
            VStack(alignment: .leading, spacing: 2) {
                Text(domain)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                Text(String(note.text.prefix(140)))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let color = note.color {
                    Circle().fill(Color(nsColor: color))
                        .frame(width: 10, height: 10)
                        .overlay { Circle().strokeBorder(palette.edge.opacity(0.52), lineWidth: 0.5) }
                        .accessibilityHidden(true)
                }
                Text(String(note.text.prefix(140)))
                    .font(.system(size: 13, design: note.kind == .color ? .monospaced : .default))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
    }

    private var metadata: some View {
        let source = note.source?.name ?? L("Unknown app")
        return TimelineView(.periodic(from: note.capturedAt, by: 60)) { tick in
            metadata(source: source, time: Self.relativeTime(note.capturedAt, now: tick.date))
        }
    }

    static func relativeTime(_ captured: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(captured) / 60))
        if minutes == 0 { return "刚刚" }
        if minutes < 60 { return "\(minutes)分钟前" }
        if minutes < 1440 { return "\(minutes / 60)小时前" }
        return "\(minutes / 1440)天前"
    }

    private func metadata(source: String, time: String) -> some View {
        let count = String(format: L(note.characterCount == 1 ? "%d character" : "%d characters"), note.characterCount)
        return Text("\(source) · \(time) · \(count)")
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(palette.secondaryInk)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func delete() {
        if !store.remove(note.id) { state.error = L("Could not update note history.") }
    }
}

private struct NoteSourceIcon: View {
    let source: ClipboardSource?
    let palette: NotePalette
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit().padding(2)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .frame(width: 28, height: 28)
        .background(palette.edge.opacity(0.08), in: .rect(cornerRadius: 7))
        .accessibilityHidden(true)
        .task(id: source?.bundleIdentifier ?? source?.bundlePath) {
            let path = source?.bundleIdentifier
                .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }
                ?? source?.bundlePath
            icon = path.map { NSWorkspace.shared.icon(forFile: $0) }
        }
    }
}

private struct NotePalette {
    let isDark: Bool

    var surface: Color {
        isDark ? Color(red: 22 / 255, green: 24 / 255, blue: 29 / 255)
               : Color(red: 246 / 255, green: 247 / 255, blue: 249 / 255)
    }

    var accent: Color {
        isDark ? Color(red: 0.72, green: 0.84, blue: 0.95) : Color.accentColor
    }

    var error: Color {
        isDark ? Color(red: 1, green: 0.75, blue: 0.72) : Color(red: 0.80, green: 0.16, blue: 0.14)
    }

    var edge: Color { isDark ? Color.white : Color.black }
    var secondaryInk: Color { isDark ? Color(white: 0.70) : Color.secondary }
    var copyInk: Color { isDark ? Color(white: 0.13) : Color.white }
    var inset: Color { isDark ? Color.black.opacity(0.24) : Color.black.opacity(0.05) }
    var searchBackground: Color { isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.055) }
    var searchBorder: Color { isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.09) }
    var outerBorderBottom: Color { isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.07) }

    func outerBorderTop(increasedContrast: Bool) -> Color {
        if isDark {
            return .white.opacity(increasedContrast ? 0.60 : 0.28)
        }
        return .black.opacity(increasedContrast ? 0.35 : 0.12)
    }

    func emptyInk(increasedContrast: Bool) -> Color {
        if isDark {
            return .white.opacity(increasedContrast ? 0.72 : 0.35)
        }
        return .black.opacity(increasedContrast ? 0.68 : 0.42)
    }

    func card(emphasized: Bool) -> Color {
        if isDark {
            return .white.opacity(emphasized ? 0.13 : 0.06)
        }
        return .white.opacity(emphasized ? 0.96 : 0.78)
    }
}

private struct NoteFrostedBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct NoteQuickLookView: NSViewRepresentable {
    let url: URL
    let text: String

    func makeNSView(context: Context) -> NSView {
        if let view = QLPreviewView(frame: .zero, style: .compact) {
            view.autostarts = true
            view.previewItem = url as NSURL
            return view
        }
        let scroll = NSTextView.scrollableTextView()
        if let textView = scroll.documentView as? NSTextView {
            textView.string = text
            textView.isEditable = false
            textView.textContainerInset = NSSize(width: 10, height: 10)
        }
        return scroll
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let preview = view as? QLPreviewView, (preview.previewItem as? URL) != url {
            preview.previewItem = url as NSURL
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}
