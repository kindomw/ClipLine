import AppKit

extension SelectionChecks {
    func checkClipboardRouting() throws {
        let imageURL = try png("Clipboard fixture.png")
        let pixels = try Data(contentsOf: imageURL)
        let document = root.appendingPathComponent("Example document.txt")
        try Data("Original file".utf8).write(to: document)
        let source = ClipboardSource(name: "Safari", bundleIdentifier: "com.apple.Safari")
        let image = NSPasteboardItem()
        image.setData(pixels, forType: .png)
        image.setString("/private/wechat/tmp/photo.png", forType: .string)
        let file = NSPasteboardItem()
        file.setString(document.absoluteString, forType: .fileURL)
        file.setString(document.path, forType: .string)
        file.setData(pixels, forType: .png)
        let webAddress = NSPasteboardItem()
        webAddress.setString("https://example.com/page", forType: .URL)
        let code = NSPasteboardItem()
        let codeText = "  let name = \"ClipLine\"\n\tprint(name)\n"
        code.setString(codeText, forType: .string)
        let rtf = NSPasteboardItem()
        rtf.setData(Data(#"{\rtf1\ansi \b Bold\b0  text}"#.utf8), forType: .rtf)
        let color = NSPasteboardItem()
        color.setString("#4e8cff", forType: .string)

        pasteboard.clearContents()
        let fallback = NSPasteboardItem()
        fallback.setString("/private/wechat/fallback.png", forType: .string)
        pasteboard.writeObjects([image, file, fallback])
        let entries = ClipboardWatcher.payloads(in: pasteboard, source: source)
        guard entries.count == 1, case .image(let actualImage) = entries[0] else {
            throw CheckFailed(message: "Document and fallback text must be ignored")
        }
        try check(ClipboardWatcher.payloads(in: pasteboard, source: source, visuals: false).isEmpty, "Disabling visual capture never leaks fallback paths to history")
        pasteboard.clearContents()
        pasteboard.writeObjects([webAddress, code, rtf, color])
        let texts = ClipboardWatcher.payloads(in: pasteboard, source: source)
        guard texts.count == 4,
              case .note(let actualLink) = texts[0],
              case .note(let actualCode) = texts[1],
              case .note(let actualRichText) = texts[2],
              case .note(let actualColor) = texts[3] else {
            throw CheckFailed(message: "Unexpected routing for the mixed pasteboard")
        }
        try check(actualImage == pixels, "Copied images win over alternate web addresses")
        try check(actualLink.kind == .link && actualLink.webURL?.host == "example.com" && actualLink.source == source,
                  "URL-only copies capture the address and source")
        try check(actualCode.text == codeText && actualRichText.text == "Bold text",
                  "Multiline whitespace survives and styled selections become plain text")
        try check(actualColor.kind == .color && actualColor.color != nil, "HEX colors carry a color swatch value")
        try check(ClipboardNote(text: "rgb(12, 34, 56)", source: nil).kind == .color,
                  "RGB strings are classified as colors")
        try check(ClipboardWatcher.payloads(in: pasteboard, source: source, visuals: false).count == 4
                  && ClipboardWatcher.payloads(in: pasteboard, source: source, notes: false).isEmpty,
                  "Each capture switch suppresses only its own channel")

        let concealed = NSPasteboardItem()
        concealed.setString("Hidden", forType: .string)
        concealed.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        let ordinary = NSPasteboardItem()
        ordinary.setString("Otherwise capturable", forType: .string)
        pasteboard.clearContents()
        try check(pasteboard.writeObjects([concealed, ordinary])
                  && ClipboardWatcher.payloads(in: pasteboard, source: source).isEmpty,
                  "A concealed item suppresses the entire pasteboard")

        let line = line()
        line.maxItems = 1
        let pinned = line.hang(imageURL, quietly: true)!
        line.pin(pinned)
        try check(line.hang(document) == nil && !line.hangKept(document), "Documents cannot enter through capture or Finder services")
        let folder = root.appendingPathComponent("disguised.png")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try check(line.hang(folder) == nil, "A folder named like an image is ignored")
        let photo = try png("external.png")
        let oldest = line.hang(photo, quietly: true)!
        line.copy(oldest)
        try check(copiedURLs == [photo] && ClipboardWatcher.payloads(in: pasteboard, source: source).isEmpty,
                  "An image copies as a file and carries ClipLine's write-back marker")
        let newestFile = try png("Newer.png")
        let newest = line.hang(newestFile, quietly: true)!
        try check(line.items.first { $0.id == oldest }?.falling == true
                  && line.items.first { $0.id == pinned }?.kept == true
                  && line.items.first { $0.id == newest }?.falling == false,
                  "Pinned cards are outside the capacity and the oldest loose card falls")
        try check(FileManager.default.fileExists(atPath: photo.path), "Eviction leaves the original Finder file in place")
        try check(Layout.cardsThatFit(width: 1512) > Layout.cardsThatFit(width: 1024),
                  "A narrower display fits fewer cards")
    }

    func checkNoteHistory() throws {
        let url = root.appendingPathComponent("history/history.json")
        let domain = "local.clipline.note-checks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = NoteStore(fileURL: url, defaults: defaults)
        try check(store.capacity == 100 && store.setCapacity(50), "Note history defaults to 100 entries and supports a capacity of 50")
        let saved = ClipboardNote(text: "https://example.org/path", source: ClipboardSource(name: "Safari"),
                                  capturedAt: Date(timeIntervalSince1970: 0))
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved])) as! [[String: Any]]
        legacy[0]["isPinned"] = true
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: legacy).write(to: url)
        let migrated = NoteStore(fileURL: url, defaults: defaults)
        try check(migrated.notes == [saved], "Legacy favorites migrate to ordinary history")
        try check(migrated.filtered(query: "SAFARI example.org").map(\.id) == [saved.id], "Search combines source and domain")
        try check(migrated.copy(saved.id, to: pasteboard) && pasteboard.string(forType: .string) == saved.text, "Migrated notes still copy in full")
        for index in 0...50 {
            guard migrated.record(ClipboardNote(text: "Entry \(index)", source: nil)) else {
                throw CheckFailed(message: "Note write \(index) failed")
            }
        }
        try check(migrated.notes.count == 50 && migrated.notes.first?.text == "Entry 50"
                  && !migrated.notes.contains { $0.text == "Entry 0" },
                  "A full history drops its oldest entry")
        let reopened = NoteStore(fileURL: url, defaults: defaults)
        try check(reopened.notes == migrated.notes && reopened.capacity == 50,
                  "Relaunch reloads the FIFO history and capacity")
        try check(!reopened.notes.contains { $0.id == saved.id }, "Former favorites are evicted in chronological order")
    }
}
