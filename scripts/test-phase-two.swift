import AppKit
import Carbon

extension SelectionChecks {
    func checkTopEdgeAndCorner() throws {
        let screen = CGRect(x: -1440, y: 170, width: 1440, height: 900)
        let band = TopEdge.menuBand(screen: screen, visible: screen, minimumHeight: 32)
        let trigger = TopEdge.revealBand(band)
        try check(trigger.width == 576 && trigger.midX == screen.midX && trigger.height == 32,
                  "The top edge covers the centered 40 percent and the menu bar height on another display")
        try check(TopEdge.contains(NSPoint(x: screen.midX, y: screen.maxY), in: trigger),
                  "The physical top edge is part of the reveal band")
        try check(!TopEdge.contains(NSPoint(x: trigger.minX - 1, y: screen.maxY), in: trigger)
                  && !TopEdge.contains(NSPoint(x: trigger.midX, y: band.minY - 1), in: trigger),
                  "The reveal band excludes pixels outside the center and below the menu bar")

        let model = line()
        let photo = try png("Corner action.png", in: Inbox.folder)
        let id = model.hang(photo, quietly: true)!
        show(model)
        let card = try grab(photo)
        let corner = NSPoint(x: GrabView.crossInset + GrabView.crossDiameter / 2,
                             y: card.bounds.maxY - GrabView.crossInset - GrabView.crossDiameter / 2)
        let point = card.convert(corner, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                               windowNumber: card.window!.windowNumber, context: nil,
                               eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        card.mouseExited(with: event(.mouseMoved))
        card.mouseDown(with: event(.leftMouseDown))
        card.mouseUp(with: event(.leftMouseUp))
        try check(model.items.first { $0.id == id }?.falling == false, "The hidden cross cannot intercept a click")

        card.mouseMoved(with: event(.mouseMoved))
        card.window?.sendEvent(event(.leftMouseDown))
        card.window?.sendEvent(event(.leftMouseUp))
        try check(model.items.first { $0.id == id }?.falling == true && !FileManager.default.fileExists(atPath: photo.path),
                  "The visible cross starts the fall and moves the card's file to Trash")
        model.putBack()
        try check(model.liveCount == 1 && FileManager.default.fileExists(atPath: photo.path),
                  "The cross action still supports undo")
    }

    func checkNotePopover() throws {
        let store = NoteStore(fileURL: root.appendingPathComponent("popover/history.json"))
        let paragraph = "这是一个用于测试展开全文的合成便签。\n" +
            Array(repeating: "The note preserves line breaks, spacing, and its entire original content.", count: 5).joined(separator: "\n")
        let samples = [
            ClipboardNote(text: "#4E8CFF", source: ClipboardSource(name: "终端", bundleIdentifier: "com.apple.Terminal")),
            ClipboardNote(text: "https://developer.apple.com/design/human-interface-guidelines", source: ClipboardSource(name: "Safari", bundleIdentifier: "com.apple.Safari")),
            ClipboardNote(text: paragraph, source: ClipboardSource(name: "备忘录", bundleIdentifier: "com.apple.Notes")),
            ClipboardNote(text: "  let project = \"ClipLine\"\n\tprint(project)\n", source: ClipboardSource(name: "文本编辑", bundleIdentifier: "com.apple.TextEdit"))
        ]
        for note in samples { _ = store.record(note) }
        let panel = NotePopoverPanel(store: store, pasteboard: pasteboard, captureEnabled: { true })
        defer { panel.dismiss(animated: false) }
        let screen = NSScreen.main!
        let icon = CGRect(x: screen.frame.midX + 115, y: screen.visibleFrame.maxY + 3, width: 18, height: 18)
        panel.show(anchor: icon)
        pump(0.5)
        try check(panel.isOpen && panel.isVisible && panel.styleMask.contains(.nonactivatingPanel),
                  "The real notes window opens as a nonactivating panel")
        try check(panel.frame.width == 350 && panel.frame.height <= screen.frame.height * 0.65
                  && abs(panel.frame.midX - icon.midX) <= 1 && abs(panel.frame.maxY - (icon.minY - 6)) <= 1,
                  "The notes window is centered six points below its icon within its height limit")
        let narrow = NotePopoverPanel.placement(center: 310, top: 480, idealHeight: 700,
                                               screen: CGRect(x: 0, y: 0, width: 320, height: 500),
                                               visible: CGRect(x: 0, y: 0, width: 320, height: 480))
        try check(narrow.maxX == 314 && narrow.height == 325, "The panel stays inside a narrow display")

        let prefix = ProcessInfo.processInfo.environment["CLIPLINE_TEST_PREVIEW_PATH"]
        var surfaceBrightness: [CGFloat] = []
        if let view = panel.contentView {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                pump(0.2)
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    if let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh - 20)?
                        .usingColorSpace(.deviceRGB) {
                        surfaceBrightness.append(color.redComponent * 0.213 + color.greenComponent * 0.715
                                                 + color.blueComponent * 0.072)
                    }
                    if let prefix {
                        try bitmap.representation(using: .png, properties: [:])?
                            .write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
                    }
                }
            }
        }
        try check(surfaceBrightness.count == 2 && surfaceBrightness.allSatisfy { $0 < 0.44 },
                  "The note surface stays dark under both light and dark application appearances")
        NSApp.appearance = nil

        func send(_ code: Int, characters: String = "") {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: panel.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code))!
            NSApp.sendEvent(key)
            pump(0.15)
        }

        let historyHeight = panel.frame.height
        pasteboard.clearContents()
        send(kVK_DownArrow)
        send(kVK_Space, characters: " ")
        try check(abs(panel.frame.height - min(NotePopoverPanel.preferredPreviewHeight, screen.frame.height * 0.65)) <= 1 && panel.isOpen,
                  "Space on the selected note opens the reading preview")
        send(kVK_Escape)
        try check(panel.isOpen && panel.frame.height == historyHeight, "Escape returns from Quick Look to the history")
        send(kVK_DownArrow)
        send(kVK_Return, characters: "\r")
        pump(0.3)
        try check(pasteboard.string(forType: .string) == samples[3].text && !panel.isOpen,
                  "Return copies the complete selected note and dismisses the panel")
        try check(ClipboardWatcher.payloads(in: pasteboard, source: nil).isEmpty,
                  "Copying a note from the real panel cannot recapture it")
    }

    func checkImageClipboardWatcher() async throws {
        let previouslyEnabled = ClipboardWatcher.visualsEnabled
        ClipboardWatcher.visualsEnabled = true
        let board = NSPasteboard.withUniqueName()
        var images: [URL] = []
        let watcher = ClipboardWatcher(pasteboard: board, onMedia: { images.append($0) }, onNote: { _ in })
        watcher.start()
        defer {
            watcher.stop()
            board.releaseGlobally()
            ClipboardWatcher.visualsEnabled = previouslyEnabled
        }

        let pngFile = try png("Inline clipboard image.png")
        let bitmap = NSBitmapImageRep(data: try Data(contentsOf: pngFile))!
        let hiddenURL = root.appendingPathComponent("Unavailable-WeChat-cache/message.png")
        let weChatItem = NSPasteboardItem()
        weChatItem.setString(hiddenURL.absoluteString, forType: .fileURL)
        weChatItem.setData(bitmap.tiffRepresentation!, forType: .tiff)
        board.clearContents()
        board.writeObjects([weChatItem])
        let firstDeadline = Date().addingTimeInterval(4)
        while images.isEmpty && Date() < firstDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        try check(images.count == 1 && images[0].pathExtension == "png",
                  "A WeChat-style unavailable file URL uses the clipboard's TIFF and saves an owned PNG")
        let preview = makeThumbnail(images[0])?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let size = "\(preview?.width ?? 0) × \(preview?.height ?? 0)"
        try check(preview?.width == 240 && preview?.height == 140,
                  "The saved image produces a thumbnail from its original pixels (\(size))")

        let jpeg = root.appendingPathComponent("Finder photo.jpg")
        try bitmap.representation(using: .jpeg, properties: [:])!.write(to: jpeg)
        board.clearContents()
        board.writeObjects([jpeg as NSURL])
        let nextDeadline = Date().addingTimeInterval(4)
        while images.count < 2 && Date() < nextDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try check(images.count == 2 && images[1].standardizedFileURL == jpeg.standardizedFileURL && makeThumbnail(jpeg) != nil
                  && FileManager.default.fileExists(atPath: jpeg.path),
                  "An image URL with no inline pixels keeps its Finder original URL")
    }
}
