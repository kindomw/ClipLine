import AppKit
import SwiftUI
import Quartz

extension SelectionChecks {
    func checkVideoPreviews() async throws {
        for ext in ["mp4", "mov", "m4v", "avi", "mkv"] {
            let file = root.appendingPathComponent("media." + ext)
            let model = line()
            guard let id = model.hang(file, quietly: true) else { throw CheckFailed(message: "Missing video card for " + ext) }
            let deadline = Date().addingTimeInterval(6)
            func hasRedFrame() -> Bool {
                guard let thumb = model.items.first(where: { $0.id == id })?.thumb,
                      let data = thumb.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
                      let pixel = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
                else { return false }
                return pixel.redComponent > 0.8 && pixel.blueComponent < 0.2
            }
            while !hasRedFrame() && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
            try check(hasRedFrame(), "The " + ext + " card shows pixels from its first video frame")
            if ["avi", "mkv"].contains(ext), let panel = QLPreviewPanel.shared() {
                QuickLook.shared.show([file], at: 0)
                QuickLook.shared.take(panel)
                var preview: URL?
                let until = Date().addingTimeInterval(6)
                repeat {
                    preview = QuickLook.shared.previewPanel(panel, previewItemAt: 0)?.previewItemURL
                    if preview?.pathExtension == "mp4" { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                } while Date() < until
                try check(preview?.pathExtension == "mp4" && preview.flatMap { makeThumbnail($0) } != nil,
                          "Quick Look receives a playable local preview for " + ext)
                QuickLook.shared.release(panel)
                panel.orderOut(nil)
                try check(preview.map { !FileManager.default.fileExists(atPath: $0.path) } == true
                          && FileManager.default.fileExists(atPath: file.path), "Closing the preview preserves the original " + ext)
            }
        }
    }

    func checkDragAttachments() throws {
        let first = root.appendingPathComponent("media.mp4")
        let second = try png("attachment.png")
        let contents = try Data(contentsOf: first)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        let writers = [GrabView.dragWriter(for: first, filenames: [first.path, second.path]), GrabView.dragWriter(for: second)]
        try check(board.writeObjects(writers),
                  "Real documents are offered as native file attachments")
        let concrete = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        try check(concrete?.map(\.standardizedFileURL) == [first, second].map(\.standardizedFileURL),
                  "A native drop reader sees both attachments in order")
        try check(try concrete?.first.map { try Data(contentsOf: $0) } == contents,
                  "The recipient opens the original attachment bytes from its URL")
        try check(board.string(forType: .string) == nil && !board.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil),
                  "The receiver sees files without a text or promised-file alternative")

        let model = line()
        let id = model.hang(first, quietly: true)!
        window?.orderOut(nil)
        let host = NSHostingView(rootView: LineView(line: model))
        host.sizingOptions = []
        let panel = LinePanel(content: host)
        panel.placeOnScreen()
        panel.orderFrontRegardless()
        window = panel
        pump(0.7)
        let card = try grab(first)
        let point = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        func event(_ kind: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                               windowNumber: card.window!.windowNumber, context: nil,
                               eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        try check(panel.updateCardUnderPointer(panel.convertPoint(toScreen: point)),
                  "The document body receives events through the real line panel")
        panel.ignoresMouseEvents = false
        panel.sendEvent(event(.leftMouseDown))
        pump(0.05)
        try check(model.pressedID == id, "Pressing a video card prepares a drag")
        panel.sendEvent(event(.leftMouseUp))
        try check(model.pressedID == nil, "Releasing the file card clears the pressed drag state")

        var opened: URL?
        model.openLocalFile = { opened = $0; return true }
        panel.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 2,
                                           clickCount: 2, pressure: 1)!)
        try check(opened?.standardizedFileURL == first.standardizedFileURL, "Double click dispatches the external video URL to the default opener")

        let inset = GrabView.crossInset + GrabView.crossDiameter / 2
        let corner = card.convert(NSPoint(x: inset, y: card.isFlipped ? inset : card.bounds.height - inset), to: nil)
        try check(panel.updateCardUnderPointer(panel.convertPoint(toScreen: corner)),
                  "The close control is inside the same native card hit region")
        let hit = panel.contentView!.hitTest(panel.contentView!.superview!.convert(corner, from: nil))
        try check(hit is NSButton, "The media cross has its own native button above the drag responder")
        // The cross is a real button, and a button tracks the mouse between
        // the press and the release. The panel is not key here, so AppKit would
        // wait for the release in a loop this check does not run; performClick
        // sends both and runs the action, as a click on it would.
        pasteboard.clearContents()
        let changeCount = pasteboard.changeCount
        (hit as? NSButton)?.performClick(nil)
        pump(0.1)
        try check(model.items.first(where: { $0.id == id })?.falling == true && FileManager.default.fileExists(atPath: first.path),
                  "Clicking the media cross through NSPanel dispatch takes down the external video and leaves its file in place")
        pump(NSEvent.doubleClickInterval + 0.05)
        try check(changeCount == pasteboard.changeCount, "Clicking the cross never copies the card")
        model.putBack()
        try check(try Data(contentsOf: first) == contents, "Undo restores the deleted document intact")
    }

    /// Use a separate invocation for the live drag so the test can finish the AppKit
    /// session by exiting without moving the user's pointer or synthesizing a global drop.
    func runAttachmentDrag() throws {
        Inbox.folder = root.appendingPathComponent("inbox", isDirectory: true)
        let model = line()
        let file = root.appendingPathComponent("media.mp4")
        let id = model.hang(file, quietly: true)!
        let host = NSHostingView(rootView: LineView(line: model))
        host.sizingOptions = []
        let panel = LinePanel(content: host)
        panel.placeOnScreen()
        panel.orderFrontRegardless()
        window = panel
        pump(0.7)
        let card = try grab(file)
        let center = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        guard panel.updateCardUnderPointer(panel.convertPoint(toScreen: center)) else {
            throw CheckFailed(message: "Attachment is outside the active card")
        }
        panel.ignoresMouseEvents = false
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 12.0)] {
            let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: center.x + offset, y: center.y),
                                       modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                                       clickCount: 1, pressure: 1)!
            NSApp.sendEvent(e)
        }
        guard model.draggingID == id else { throw CheckFailed(message: "The document drag did not start") }
        let receiver = Process()
        receiver.executableURL = Bundle.main.executableURL
        receiver.arguments = [root.path, "--receive-attachment"]
        receiver.terminationHandler = { process in exit(process.terminationStatus) }
        try receiver.run()
    }

    static func receiveAttachment(in root: URL) throws {
        let files = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let expected = root.appendingPathComponent("media.mp4").standardizedFileURL
        let paths = NSPasteboard(name: .drag).propertyList(forType: .init("NSFilenamesPboardType")) as? [String]
        let normalizedPaths = paths?.map { URL(fileURLWithPath: $0).standardizedFileURL }
        guard normalizedPaths == [expected], files?.count == 1, let received = files?.first, received.standardizedFileURL == expected,
              try Data(contentsOf: received) == Data(contentsOf: expected) else {
            throw CheckFailed(message: "The native drag yielded \(files?.count ?? 0) file URLs and \(paths?.count ?? 0) legacy paths, expected the same fixture in both")
        }
        print("PASS: A second process read the original filename and bytes from the card's live AppKit drag session")
    }

    func checkChannelMenus() throws {
        let model = line()
        let store = NoteStore(fileURL: root.appendingPathComponent("status-menu/history.json"))
        let delegate = AppDelegate(line: model, noteStore: store)
        let lineSettings = delegate.settingsMenu(for: .line)
        let noteSettings = delegate.settingsMenu(for: .notes)
        delegate.menuNeedsUpdate(lineSettings)
        delegate.menuNeedsUpdate(noteSettings)

        let lineTitles = lineSettings.items.map(\.title)
        let noteTitles = noteSettings.items.map(\.title)
        try check(lineSettings !== noteSettings && lineTitles.contains(L("Handle screenshots"))
                  && lineTitles.contains(L("Copied images and videos")) && !lineTitles.contains(L("Note history capacity")),
                  "The clothesline menu contains capture settings for the visual channel")
        try check(noteTitles.contains(L("Copied text, links and colors")) && noteTitles.contains(L("Note history capacity"))
                  && !noteTitles.contains(L("Handle screenshots")) && !noteTitles.contains(L("Keep on line")),
                  "The notes menu owns history settings without screenshot controls")

        let lineIcon = AnimatedStatusIcon(channel: .line, elapsed: nil).image(scale: 2).tiffRepresentation
        let noteIcon = AnimatedStatusIcon(channel: .notes, elapsed: nil).image(scale: 2).tiffRepresentation
        try check(lineIcon != nil && noteIcon != nil && lineIcon != noteIcon,
                  "The menu bar uses separate calendar-heart and clipboard glyphs")
        for channel in StatusChannel.allCases {
            func frame(_ elapsed: Double?) throws -> NSBitmapImageRep {
                let icon = AnimatedStatusIcon(channel: channel, elapsed: elapsed).image(scale: 2)
                guard icon.isTemplate, icon.size == NSSize(width: 15, height: 15),
                      let data = icon.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else {
                    throw CheckFailed(message: "Expected an 15 pt template frame")
                }
                return bitmap
            }
            func coverage(_ bitmap: NSBitmapImageRep) -> Int {
                var result = 0
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 {
                        result += 1
                    }
                }
                return result
            }
            let start = try coverage(frame(0))
            let partial = try coverage(frame(channel == .line ? 0.3 : 0.19))
            let rest = try coverage(frame(nil))
            let end = try coverage(frame(AnimatedStatusIcon.duration(channel)))
            // The line's rope adds ink as it draws in; the notes card is solid
            // and its text lines are knocked out of it, so its ink falls as
            // they appear. Either way the frame is drawn in, differs from the
            // resting one, and settles on it.
            try check(start == 0 && partial > 0 && partial != rest && abs(rest - end) <= 2,
                      "The \(channel.rawValue) template draws in and settles on its full native path")
        }

    }
}
