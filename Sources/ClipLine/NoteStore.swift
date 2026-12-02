import AppKit
import Combine
import os

struct ClipboardSource: Codable, Equatable {
    let name: String
    let bundleIdentifier: String?
    let bundlePath: String?

    init(name: String, bundleIdentifier: String? = nil, bundlePath: String? = nil) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
    }

    init?(_ application: NSRunningApplication?) {
        guard let application, let name = application.localizedName else { return nil }
        self.init(name: name, bundleIdentifier: application.bundleIdentifier, bundlePath: application.bundleURL?.path)
    }
}

struct ClipboardNote: Identifiable, Codable, Equatable {
    enum Kind: String {
        case text, link, color
    }

    let id: UUID
    let text: String
    let source: ClipboardSource?
    let capturedAt: Date

    init(text: String, source: ClipboardSource?, capturedAt: Date = .now) {
        id = UUID()
        self.text = text
        self.source = source
        self.capturedAt = capturedAt
    }

    var kind: Kind {
        if webURL != nil { return .link }
        if color != nil { return .color }
        return .text
    }

    var webURL: URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: \.isWhitespace),
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        return components.url
    }

    var characterCount: Int { text.count }

    var color: NSColor? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") {
            let digits = String(value.dropFirst())
            guard [3, 4, 6, 8].contains(digits.count),
                  digits.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            let expanded = digits.count <= 4 ? digits.map { String(repeating: $0, count: 2) }.joined() : digits
            let hex = expanded.count == 6 ? expanded + "ff" : expanded
            guard let rgba = UInt32(hex, radix: 16) else { return nil }
            return NSColor(srgbRed: Double((rgba >> 24) & 0xff) / 255,
                           green: Double((rgba >> 16) & 0xff) / 255,
                           blue: Double((rgba >> 8) & 0xff) / 255,
                           alpha: Double(rgba & 0xff) / 255)
        }

        guard let open = value.firstIndex(of: "("), value.last == ")" else { return nil }
        let name = value[..<open]
        guard name == "rgb" || name == "rgba" else { return nil }

        let body = value[value.index(after: open)..<value.index(before: value.endIndex)]
        let components = body.contains(",")
            ? body.split(separator: ",", omittingEmptySubsequences: false)
            : body.split(whereSeparator: { $0.isWhitespace || $0 == "/" })
        guard components.count == 3 || components.count == 4 else { return nil }
        let rgb = components.prefix(3).compactMap { Self.colorComponent($0, scale: 255) }
        guard rgb.count == 3 else { return nil }
        let alpha = components.count == 4 ? Self.colorComponent(components[3], scale: 1) : 1
        guard let alpha else { return nil }
        return NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: alpha)
    }

    private static func colorComponent(_ raw: Substring, scale: Double) -> Double? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let percent = value.hasSuffix("%")
        let maxValue = percent ? 100 : scale
        guard let number = Double(percent ? String(value.dropLast()) : value),
              (0...maxValue).contains(number) else { return nil }
        return number / maxValue
    }
}

@MainActor
final class NoteStore: ObservableObject {
    static let capacityChoices = [50, 100, 200]
    private static let defaultCapacity = 100
    private static let capacityKey = "noteHistoryCapacity"
    private static let logger = Logger(subsystem: "local.clipline.ClipLine", category: "note-history")
    private static let defaultURL = URL.applicationSupportDirectory
        .appendingPathComponent("ClipLine/NoteHistory/history.json")

    @Published private(set) var notes: [ClipboardNote] = []
    @Published private(set) var capacity: Int
    private let fileURL: URL
    private let defaults: UserDefaults
    private var canWrite = true

    init(fileURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.fileURL = fileURL ?? Self.defaultURL
        self.defaults = defaults
        let savedCapacity = defaults.integer(forKey: Self.capacityKey)
        capacity = Self.capacityChoices.contains(savedCapacity) ? savedCapacity : Self.defaultCapacity

        do {
            let data = try Data(contentsOf: self.fileURL)
            let saved = try JSONDecoder().decode([ClipboardNote].self, from: data)
            notes = saved
            let trimmed = Self.trimmed(saved, to: capacity)
            let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
            if trimmed != saved || rows?.contains(where: { $0["isPinned"] != nil }) == true { commit(trimmed) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A fresh install creates its history on the first capture.
        } catch {
            canWrite = false
            Self.logger.error("Could not read note history: \(error.localizedDescription, privacy: .private)")
        }
    }

    @discardableResult
    func record(_ note: ClipboardNote) -> Bool {
        guard !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let deduplicated = notes.filter { $0.text != note.text }
        return commit(Self.trimmed([note] + deduplicated, to: capacity))
    }

    @discardableResult
    func setCapacity(_ value: Int) -> Bool {
        guard Self.capacityChoices.contains(value) else { return false }
        if value == capacity { return true }
        let trimmed = Self.trimmed(notes, to: value)
        guard trimmed == notes || commit(trimmed) else { return false }
        defaults.set(value, forKey: Self.capacityKey)
        capacity = value
        return true
    }

    @discardableResult
    func remove(_ id: ClipboardNote.ID) -> Bool {
        let updated = notes.filter { $0.id != id }
        return updated.count != notes.count && commit(updated)
    }

    @discardableResult
    func clearAll() -> Bool {
        guard !notes.isEmpty else { return false }
        return commit([])
    }

    func filtered(query: String) -> [ClipboardNote] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return notes.filter { note in
            let searchable = [note.text, note.webURL?.host, note.source?.name].compactMap { $0 }
            return words.allSatisfy { word in searchable.contains { $0.localizedStandardContains(word) } }
        }
    }

    @discardableResult
    func copy(_ id: ClipboardNote.ID, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let note = notes.first(where: { $0.id == id }) else { return false }
        let item = NSPasteboardItem()
        item.setString(note.text, forType: .string)
        item.setData(Data(), forType: selfCopyType)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    private static func trimmed(_ notes: [ClipboardNote], to capacity: Int) -> [ClipboardNote] {
        Array(notes.sorted { $0.capturedAt > $1.capturedAt }.prefix(capacity))
    }

    @discardableResult
    private func commit(_ updated: [ClipboardNote]) -> Bool {
        guard canWrite else { return false }
        do {
            let data = try JSONEncoder().encode(updated)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: fileURL, options: .atomic)
            notes = updated
            return true
        } catch {
            Self.logger.error("Could not write note history: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }
}
