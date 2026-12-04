import AppKit
import Carbon
import SwiftUI

enum ShortcutSlot: String, CaseIterable, Identifiable {
    case captureArea
    case captureFull
    case recordScreen
    case showLine
    case searchLine
    case notes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .captureArea: return L("Smart Screenshot")
        case .captureFull: return L("Fullscreen Screenshot")
        case .recordScreen: return L("Start / Stop Recording")
        case .showLine: return L("Show line")
        case .searchLine: return L("Search the line")
        case .notes: return L("Clipboard history")
        }
    }

    var shortcut: Shortcut? {
        get {
            switch self {
            case .captureArea: return Shortcut.captureArea
            case .captureFull: return Shortcut.captureFull
            case .recordScreen: return Shortcut.recordScreen
            case .showLine: return Shortcut.current
            case .searchLine: return Shortcut.search
            case .notes: return Shortcut.notes
            }
        }
        nonmutating set {
            switch self {
            case .captureArea: Shortcut.captureArea = newValue
            case .captureFull: Shortcut.captureFull = newValue
            case .recordScreen: Shortcut.recordScreen = newValue
            case .showLine: Shortcut.current = newValue
            case .searchLine: Shortcut.search = newValue
            case .notes: Shortcut.notes = newValue
            }
        }
    }
}

enum ShortcutConflict: Equatable {
    case internalConflict(existingTitle: String)
    case systemConflict
    case commonConflict

    var message: String {
        switch self {
        case .internalConflict(let title):
            return String(format: L("Shortcut conflicts with “%@”"), title)
        case .systemConflict:
            return L("Conflicts with a macOS system shortcut and may not trigger reliably")
        case .commonConflict:
            return L("Conflicts with a common system/app shortcut")
        }
    }

    var canForceUse: Bool {
        switch self {
        case .internalConflict: return false
        case .systemConflict, .commonConflict: return true
        }
    }
}

struct PendingShortcutConflict: Equatable {
    let slot: ShortcutSlot
    let candidate: Shortcut
    let conflict: ShortcutConflict
}

/// Three-tier shortcut conflict validator:
/// 1. ClipLine internal slots
/// 2. macOS enabled system symbolic hotkeys (CopySymbolicHotKeys) & Carbon registration probe
/// 3. High-frequency common macOS Cmd shortcuts (⌘C/V/X/Z/A/S/Q/W/H/M/Tab)
enum ShortcutConflictChecker {
    private static let commonCmdKeyCodes: Set<Int> = [
        kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z,
        kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_Q, kVK_ANSI_W,
        kVK_ANSI_H, kVK_ANSI_M, kVK_Tab
    ]

    @MainActor
    static func check(_ candidate: Shortcut, for slot: ShortcutSlot) -> ShortcutConflict? {
        // Tier 1: ClipLine internal conflict
        if let existing = ShortcutSlot.allCases.first(where: { $0 != slot && $0.shortcut == candidate }) {
            return .internalConflict(existingTitle: existing.title)
        }

        // Tier 2: macOS system symbolic hotkeys (enabled only)
        if matchesEnabledSystemSymbolicHotKey(candidate) {
            return .systemConflict
        }
        // Also probe live Carbon registration
        let probe = HotKey(candidate) {}
        if probe == nil {
            return .systemConflict
        }
        _ = probe

        // Tier 3: High-frequency common system/app shortcuts
        let normalizedMods = candidate.modifiers.intersection([.command, .control, .option, .shift])
        if normalizedMods == .command && commonCmdKeyCodes.contains(candidate.keyCode) {
            return .commonConflict
        }

        return nil
    }

    private static func matchesEnabledSystemSymbolicHotKey(_ candidate: Shortcut) -> Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let list = unmanaged?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        let targetMods = candidate.modifiers.intersection([.command, .control, .option, .shift])
        for entry in list {
            guard let enabled = entry[kHISymbolicHotKeyEnabled] as? Bool, enabled else { continue }
            guard let code = entry[kHISymbolicHotKeyCode] as? Int, code == candidate.keyCode else { continue }
            guard let rawMods = entry[kHISymbolicHotKeyModifiers] as? UInt else { continue }
            let mods = NSEvent.ModifierFlags(rawValue: rawMods).intersection([.command, .control, .option, .shift])
            if mods == targetMods {
                return true
            }
        }
        return false
    }
}

@MainActor
final class ShortcutSettingsController: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = ShortcutSettingsController()

    @Published var recordingSlot: ShortcutSlot?
    @Published var pendingConflict: PendingShortcutConflict?
    @Published var availableSlot: ShortcutSlot?
    @Published private(set) var revision = 0

    var onSuspendHotKeys: () -> Void = {}
    var onResumeHotKeys: () -> Void = {}

    private var window: NSWindow?
    private var monitor: Any?
    private var availableClearWork: DispatchWorkItem?

    func show() {
        if let window {
            revision += 1
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingView(rootView: ShortcutSettingsView(controller: self))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 410),
                           styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = L("Shortcut Settings")
        win.contentView = host
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        window = win
        revision += 1
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func startRecording(_ slot: ShortcutSlot) {
        stopRecording()
        pendingConflict = nil
        availableSlot = nil
        recordingSlot = slot
        onSuspendHotKeys()

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let activeSlot = self.recordingSlot else { return event }
            let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            if event.keyCode == UInt16(kVK_Escape) && plain {
                self.stopRecording()
                return nil
            }
            if (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) && plain {
                activeSlot.shortcut = nil
                self.pendingConflict = nil
                self.stopRecording()
                return nil
            }
            guard let candidate = Shortcut(event: event) else {
                NSSound.beep()
                return nil
            }
            if let conflict = ShortcutConflictChecker.check(candidate, for: activeSlot) {
                NSSound.beep()
                self.pendingConflict = PendingShortcutConflict(slot: activeSlot, candidate: candidate, conflict: conflict)
                self.stopRecording()
                return nil
            }
            activeSlot.shortcut = candidate
            self.pendingConflict = nil
            self.stopRecording()
            self.flashAvailable(for: activeSlot)
            return nil
        }
    }

    func useConflictingAnyway() {
        guard let pending = pendingConflict, pending.conflict.canForceUse else { return }
        pending.slot.shortcut = pending.candidate
        pendingConflict = nil
        onResumeHotKeys()
        revision += 1
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recordingSlot != nil {
            recordingSlot = nil
            onResumeHotKeys()
            revision += 1
        }
    }

    func restoreDefaults() {
        stopRecording()
        Shortcut.resetDefaults()
        pendingConflict = nil
        availableSlot = nil
        onResumeHotKeys()
        revision += 1
    }

    func close() {
        stopRecording()
        pendingConflict = nil
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
        pendingConflict = nil
    }

    private func flashAvailable(for slot: ShortcutSlot) {
        availableClearWork?.cancel()
        availableSlot = slot
        let work = DispatchWorkItem { [weak self] in
            if self?.availableSlot == slot {
                self?.availableSlot = nil
            }
        }
        availableClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }
}

private struct ShortcutSettingsView: View {
    @ObservedObject var controller: ShortcutSettingsController
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        let _ = controller.revision
        let _ = localization.revision
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Shortcut Settings"))
                .font(.system(size: 15, weight: .semibold))

            VStack(spacing: 8) {
                ForEach(ShortcutSlot.allCases) { slot in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(slot.title)
                                .font(.system(size: 13))
                            if controller.availableSlot == slot {
                                Label(L("Available"), systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.green)
                                    .transition(.opacity)
                            }
                            Spacer()
                            Button {
                                if controller.recordingSlot == slot {
                                    controller.stopRecording()
                                } else {
                                    controller.startRecording(slot)
                                }
                            } label: {
                                let isRecording = controller.recordingSlot == slot
                                Text(isRecording ? L("Press shortcut… (Esc to cancel)") : (slot.shortcut?.display ?? L("None")))
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .foregroundStyle(isRecording ? Color.white : Color.primary)
                                    .lineLimit(1)
                                    .frame(minWidth: isRecording ? 196 : 112)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isRecording ? Color.accentColor : Color.primary.opacity(0.07))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(isRecording ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        if let pending = controller.pendingConflict, pending.slot == slot {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.orange)
                                Text(pending.conflict.message)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                if pending.conflict.canForceUse {
                                    Button(L("Use Anyway")) {
                                        controller.useConflictingAnyway()
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                Button(L("Re-record")) {
                                    controller.startRecording(slot)
                                }
                                .font(.system(size: 11, weight: .medium))
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.orange.opacity(0.14))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.orange.opacity(0.42), lineWidth: 0.75)
                            )
                        }
                    }
                }
            }

            Text(L("Click a shortcut to record. Press Escape to cancel or Delete to clear."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            HStack {
                Button(L("Restore Defaults")) {
                    controller.restoreDefaults()
                }
                Spacer()
                Button(L("Done")) {
                    controller.close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 410)
    }
}
