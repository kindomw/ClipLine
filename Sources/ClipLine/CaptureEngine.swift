import AppKit
import ApplicationServices
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct CaptureWindowTarget {
    let rect: CGRect
    let pid: pid_t
    let subRects: [CGRect]
    var isSystemBar: Bool = false
}

enum CaptureOverlayMode {
    case screenshot
    case recording
}

/// Native built-in screenshot & recording selection engine: freezes Retina displays via ScreenCaptureKit,
/// pre-captures window Z-order & AXUIElement sub-regions BEFORE showing the overlay,
/// provides 8-handle refinement + vector/mosaic annotations, and delivers directly to the Clothesline.
@MainActor
final class CaptureEngine {
    static let shared = CaptureEngine()

    /// Whether built-in captures are also copied to the system clipboard (default ON).
    static var copiesToClipboard: Bool {
        get { !UserDefaults.standard.bool(forKey: "captureCopyToClipboardOff") }
        set { UserDefaults.standard.set(!newValue, forKey: "captureCopyToClipboardOff") }
    }

    /// Whether ClipLine also watches macOS's system screenshot folder (default OFF to avoid duplicates).
    static var watchesSystemScreenshots: Bool {
        get { UserDefaults.standard.bool(forKey: "watchSystemScreenshots") }
        set { UserDefaults.standard.set(newValue, forKey: "watchSystemScreenshots") }
    }

    /// Called when a screenshot is completed and saved to Inbox (url, screenRect).
    var onCaptured: ((URL, CGRect?) -> Void)?

    /// Called when the user confirms a recording region (screen, selectionInScreen, systemAudio, microphone, initialCover).
    var onStartRecording: ((NSScreen, CGRect, Bool, Bool, NSImage?) -> Void)?

    private var activeOverlays: [CaptureOverlayWindow] = []
    private var isCapturing = false

    func startAreaCapture() {
        startSelection(mode: .screenshot)
    }

    func startRecordingSelection() {
        startSelection(mode: .recording)
    }

    private func startSelection(mode: CaptureOverlayMode) {
        guard !isCapturing else { return }
        guard ensureScreenCapturePermission() else { return }
        isCapturing = true

        Task {
            do {
                // Pre-capture windows, AXUIElement sub-regions, and frozen screen snapshots BEFORE showing any overlay!
                let targets = Self.captureWindowTargetsWithSubRegions()
                let snapshots = try await captureAllScreens()
                guard !snapshots.isEmpty else {
                    self.isCapturing = false
                    return
                }
                self.presentOverlays(mode: mode, snapshots: snapshots, targets: targets)
            } catch {
                self.isCapturing = false
                log.error("Built-in capture failed: \(error.localizedDescription, privacy: .public)")
                NSSound.beep()
            }
        }
    }

    func captureFullscreen() {
        guard !isCapturing else { return }
        guard ensureScreenCapturePermission() else { return }
        isCapturing = true

        let targetScreen = LinePanel.screenUnderPointer() ?? NSScreen.main ?? NSScreen.screens.first
        Task {
            defer { self.isCapturing = false }
            guard let screen = targetScreen else { return }
            do {
                let snapshots = try await captureAllScreens(only: screen)
                guard let snap = snapshots.first else { return }
                if let url = Self.savePNG(snap.image) {
                    if Self.copiesToClipboard {
                        Self.writeImageToClipboard(snap.image, fileURL: url)
                    }
                    self.onCaptured?(url, screen.frame)
                }
            } catch {
                log.error("Built-in fullscreen capture failed: \(error.localizedDescription, privacy: .public)")
                NSSound.beep()
            }
        }
    }

    func cancelActiveCapture() {
        for win in activeOverlays {
            win.orderOut(nil)
            win.close()
        }
        activeOverlays.removeAll()
        isCapturing = false
        NSCursor.arrow.set()
    }

    func ensureScreenCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()
        let alert = NSAlert()
        alert.messageText = L("Screen Recording Permission Required")
        alert.informativeText = L("Allow ClipLine in System Settings → Privacy & Security → Screen Recording, then try again.")
        if let icon = NSImage(named: "ClipLine") ?? NSApp.applicationIconImage { alert.icon = icon }
        alert.addButton(withTitle: L("Open System Settings"))
        alert.addButton(withTitle: L("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }

    struct ScreenSnapshot {
        let screen: NSScreen
        let image: CGImage
        let scale: CGFloat
    }

    private func captureAllScreens(only target: NSScreen? = nil) async throws -> [ScreenSnapshot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screens = target.map { [$0] } ?? NSScreen.screens
        var results: [ScreenSnapshot] = []

        for screen in screens {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else { continue }
            let scale = screen.backingScaleFactor
            let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Int(screen.frame.width * scale)
            config.height = Int(screen.frame.height * scale)
            config.scalesToFit = false
            config.showsCursor = false
            config.captureResolution = .best
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            results.append(ScreenSnapshot(screen: screen, image: cgImage, scale: scale))
        }
        return results
    }

    private func presentOverlays(mode: CaptureOverlayMode, snapshots: [ScreenSnapshot], targets: [CaptureWindowTarget]) {
        cancelActiveCapture()
        isCapturing = true
        let pointerScreen = LinePanel.screenUnderPointer() ?? NSScreen.main

        var overlays: [CaptureOverlayWindow] = []
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let menuBarSubRects = Self.collectMenuBarSubRects(mainHeight: mainHeight)
        let axDockRects = Self.collectDockAXRects(mainHeight: mainHeight)

        for snap in snapshots {
            let sf = snap.screen.frame
            let vf = snap.screen.visibleFrame
            var screenTargets: [CaptureWindowTarget] = []

            // 1. Top menu bar of this display (height = screen.frame.maxY - visibleFrame.maxY)
            let menuBarHeight = sf.maxY - vf.maxY
            if menuBarHeight >= 18 {
                let globalMenuBar = CGRect(x: sf.minX, y: vf.maxY, width: sf.width, height: menuBarHeight)
                let localMenuBar = CGRect(x: 0, y: sf.height - menuBarHeight, width: sf.width, height: menuBarHeight)
                let localMenuSubs = menuBarSubRects.compactMap { sub -> CGRect? in
                    let c = sub.intersection(globalMenuBar)
                    guard !c.isNull, c.width >= 24, c.height >= 16, c.width < sf.width * 0.92 else { return nil }
                    return CGRect(x: c.minX - sf.minX, y: c.minY - sf.minY, width: c.width, height: c.height)
                }
                screenTargets.append(CaptureWindowTarget(rect: localMenuBar, pid: 0, subRects: localMenuSubs, isSystemBar: true))
            }

            // 2. Dock capsule (Method A: AXUIElement AXList of com.apple.dock; Method B: NSScreen visibleFrame margin fallback)
            var addedDockOnScreen = false
            for dockRect in axDockRects {
                let c = dockRect.intersection(sf)
                guard !c.isNull, c.width >= 32, c.height >= 24 else { continue }
                let localDock = CGRect(x: c.minX - sf.minX, y: c.minY - sf.minY, width: c.width, height: c.height)
                screenTargets.append(CaptureWindowTarget(rect: localDock, pid: 0, subRects: [], isSystemBar: true))
                addedDockOnScreen = true
            }
            if !addedDockOnScreen {
                if vf.minY > sf.minY + 4 {
                    let h = vf.minY - sf.minY
                    screenTargets.append(CaptureWindowTarget(
                        rect: CGRect(x: 0, y: 0, width: sf.width, height: h),
                        pid: 0, subRects: [], isSystemBar: true
                    ))
                } else if vf.minX > sf.minX + 4 {
                    let w = vf.minX - sf.minX
                    screenTargets.append(CaptureWindowTarget(
                        rect: CGRect(x: 0, y: vf.minY - sf.minY, width: w, height: vf.height),
                        pid: 0, subRects: [], isSystemBar: true
                    ))
                } else if sf.maxX > vf.maxX + 4 {
                    let w = sf.maxX - vf.maxX
                    screenTargets.append(CaptureWindowTarget(
                        rect: CGRect(x: vf.maxX - sf.minX, y: vf.minY - sf.minY, width: w, height: vf.height),
                        pid: 0, subRects: [], isSystemBar: true
                    ))
                }
            }

            // 3. Z-ordered App windows (+ AX sub-regions)
            for target in targets {
                let clipped = target.rect.intersection(sf)
                let minH: CGFloat = target.isSystemBar ? 24 : 40
                guard !clipped.isNull, clipped.width >= 40, clipped.height >= minH else { continue }
                let localRect = CGRect(x: clipped.minX - sf.minX,
                                       y: clipped.minY - sf.minY,
                                       width: clipped.width, height: clipped.height)
                let localSubs = target.subRects.compactMap { sub -> CGRect? in
                    let c = sub.intersection(clipped)
                    guard !c.isNull, c.width >= 30, c.height >= 30 else { return nil }
                    return CGRect(x: c.minX - sf.minX, y: c.minY - sf.minY, width: c.width, height: c.height)
                }
                screenTargets.append(CaptureWindowTarget(rect: localRect, pid: target.pid, subRects: localSubs, isSystemBar: target.isSystemBar))
            }

            // 4. Desktop workspace fallback (screen.visibleFrame) when pointer is not over any window/bar
            if vf.width >= 40, vf.height >= 40 {
                let localDesktop = CGRect(x: vf.minX - sf.minX, y: vf.minY - sf.minY, width: vf.width, height: vf.height)
                screenTargets.append(CaptureWindowTarget(rect: localDesktop, pid: 0, subRects: [], isSystemBar: true))
            }
            let overlay = CaptureOverlayWindow(
                mode: mode,
                snapshot: snap,
                windowTargets: screenTargets,
                onActivate: { [weak self] active in
                    self?.clearOtherSelections(except: active)
                },
                onComplete: { [weak self] cgImage, screenRect, copyOnly in
                    self?.finishCapture(image: cgImage, screenRect: screenRect, copyOnly: copyOnly)
                },
                onStartRecording: { [weak self] screen, screenRect, systemAudio, mic, cover in
                    self?.cancelActiveCapture()
                    self?.onStartRecording?(screen, screenRect, systemAudio, mic, cover)
                },
                onCancel: { [weak self] in
                    self?.cancelActiveCapture()
                }
            )
            overlays.append(overlay)
        }
        activeOverlays = overlays
        NSApp.activate(ignoringOtherApps: true)
        for overlay in overlays {
            overlay.orderFrontRegardless()
        }
        if let primary = overlays.first(where: { $0.captureScreen == pointerScreen }) ?? overlays.first {
            primary.makeKeyAndOrderFront(nil)
        }
    }

    private func clearOtherSelections(except active: CaptureOverlayWindow) {
        for win in activeOverlays where win !== active {
            win.resetToIdle()
        }
    }

    private func finishCapture(image: CGImage, screenRect: CGRect, copyOnly: Bool) {
        cancelActiveCapture()
        if copyOnly {
            Self.writeImageToClipboard(image, fileURL: nil)
            SoundFeedback.play("Tink", volume: 0.25)
            return
        }
        guard let url = Self.savePNG(image) else {
            NSSound.beep()
            return
        }
        if Self.copiesToClipboard {
            Self.writeImageToClipboard(image, fileURL: url)
        }
        onCaptured?(url, screenRect)
    }

    // MARK: - Pre-Capture Window & AXUIElement Snapshot

    private static let containerRoles: Set<String> = [
        "AXScrollArea", "AXSplitGroup", "AXGroup", "AXWebArea",
        "AXTable", "AXOutline", "AXImage", "AXToolbar", "AXTabGroup",
        "AXTextArea", "AXTextField", "AXList", "AXBrowser", "AXSheet"
    ]

    /// Pre-captures Dock bar, Z-ordered standard app windows (layer == 0, >= 40×40), and
    /// traverses AXUIElement container nodes for the top 3 visible windows BEFORE overlay appears.
    private static func captureWindowTargetsWithSubRegions() -> [CaptureWindowTarget] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
              let mainHeight = NSScreen.screens.first?.frame.maxY else { return [] }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let axTrusted = AXIsProcessTrusted()
        let screens = NSScreen.screens

        var dockTargets: [CaptureWindowTarget] = []
        var rawAppTargets: [(rect: CGRect, pid: pid_t)] = []

        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 40, cgRect.height >= 24 else { continue }

            let appKitRect = CGRect(x: cgRect.minX, y: mainHeight - cgRect.maxY,
                                    width: cgRect.width, height: cgRect.height)

            // Capture Dock bar (kCGDockWindowLevel is 20; ignore full-screen desktop/wallpaper windows owned by Dock)
            if ownerName == "Dock", layer >= 15 {
                let coversWholeScreen = screens.contains { s in
                    appKitRect.width >= s.frame.width * 0.95 && appKitRect.height >= s.frame.height * 0.95
                }
                if !coversWholeScreen {
                    dockTargets.append(CaptureWindowTarget(rect: appKitRect, pid: pid, subRects: [], isSystemBar: true))
                }
                continue
            }

            // Standard application windows (layer == 0)
            guard layer == 0, cgRect.height >= 40 else { continue }
            if ownerName == "Window Server" || ownerName == "Wallpaper" || ownerName == "Dock" { continue }
            rawAppTargets.append((appKitRect, pid))
        }

        // Traverse AXUIElement hierarchy for the top 3 visible App windows (deduped by PID).
        var axSubCache: [pid_t: [CGRect]] = [:]
        if axTrusted {
            var queriedPIDs = Set<pid_t>()
            for target in rawAppTargets.prefix(3) {
                if queriedPIDs.insert(target.pid).inserted {
                    axSubCache[target.pid] = collectAXSubRects(for: target.pid, mainHeight: mainHeight)
                }
            }
        }

        let appTargets = rawAppTargets.map { item -> CaptureWindowTarget in
            let winArea = item.rect.width * item.rect.height
            let subs = (axSubCache[item.pid] ?? []).compactMap { sub -> CGRect? in
                let clipped = sub.intersection(item.rect)
                guard !clipped.isNull, clipped.width >= 30, clipped.height >= 30 else { return nil }
                let area = clipped.width * clipped.height
                // Ignore sub-regions that are essentially identical to the whole window.
                guard area < winArea * 0.96 else { return nil }
                return clipped
            }
            return CaptureWindowTarget(rect: item.rect, pid: item.pid, subRects: subs)
        }

        return dockTargets + appTargets
    }

    /// Method A for Dock snapping: queries com.apple.dock's AXList container for the exact visible Dock capsule rect.
    private static func collectDockAXRects(mainHeight: CGFloat) -> [CGRect] {
        guard AXIsProcessTrusted(), mainHeight > 0,
              let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return []
        }
        let axApp = AXUIElementCreateApplication(dockApp.processIdentifier)
        var childrenVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXChildrenAttribute as CFString, &childrenVal) == .success,
              let children = childrenVal as? [AXUIElement] else { return [] }

        var results: [CGRect] = []
        for child in children {
            var roleVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleVal) == .success,
               let role = roleVal as? String, role == "AXList",
               let rect = axFrame(of: child, mainHeight: mainHeight),
               rect.width >= 32, rect.height >= 24 {
                results.append(rect)
            }
        }
        return results
    }

    /// Uses AXUIElementCreateSystemWide() to probe left app menu cluster and right status bar icon cluster
    /// inside the top menu bar so hovering over them can snap precisely (while empty space snaps the whole bar).
    private static func collectMenuBarSubRects(mainHeight: CGFloat) -> [CGRect] {
        guard AXIsProcessTrusted(), mainHeight > 0 else { return [] }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedAppVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &focusedAppVal) == .success,
              let focusedApp = focusedAppVal else { return [] }
        let appElement = focusedApp as! AXUIElement

        var results: [CGRect] = []
        for attr in [kAXMenuBarAttribute, kAXExtrasMenuBarAttribute] {
            var barVal: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, attr as CFString, &barVal) == .success,
                  let barObj = barVal else { continue }
            let barElement = barObj as! AXUIElement
            var childrenVal: CFTypeRef?
            guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &childrenVal) == .success,
                  let children = childrenVal as? [AXUIElement], !children.isEmpty else { continue }
            var unionRect = CGRect.null
            for child in children.prefix(32) {
                if let r = axFrame(of: child, mainHeight: mainHeight) {
                    unionRect = unionRect.union(r)
                }
            }
            if !unionRect.isNull, unionRect.width >= 24, unionRect.height >= 16 {
                results.append(unionRect)
            }
        }
        return results
    }

    private static func collectAXSubRects(for pid: pid_t, mainHeight: CGFloat) -> [CGRect] {
        let app = AXUIElementCreateApplication(pid)
        var windowsVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsVal) == .success,
              let axWindows = windowsVal as? [AXUIElement], !axWindows.isEmpty else { return [] }

        var results: [CGRect] = []
        var queue: [(element: AXUIElement, depth: Int)] = axWindows.prefix(2).map { ($0, 0) }
        var visited = 0
        let maxNodes = 200
        let maxDepth = 6

        while !queue.isEmpty && visited < maxNodes {
            let (node, depth) = queue.removeFirst()
            visited += 1

            if depth > 0 {
                var roleVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleVal) == .success,
                   let role = roleVal as? String, containerRoles.contains(role),
                   let frame = axFrame(of: node, mainHeight: mainHeight),
                   frame.width >= 30, frame.height >= 30 {
                    results.append(frame)
                }
            }

            guard depth < maxDepth else { continue }
            var childrenVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXVisibleChildrenAttribute as CFString, &childrenVal) == .success,
               let visibleChildren = childrenVal as? [AXUIElement], !visibleChildren.isEmpty {
                for child in visibleChildren.prefix(24) {
                    queue.append((child, depth + 1))
                }
            } else if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenVal) == .success,
                      let children = childrenVal as? [AXUIElement] {
                for child in children.prefix(24) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return results
    }

    private static func axFrame(of element: AXUIElement, mainHeight: CGFloat) -> CGRect? {
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let posAX = posVal, let sizeAX = sizeVal else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posAX as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeAX as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        let appKitY = mainHeight - pos.y - size.height
        return CGRect(x: pos.x, y: appKitY, width: size.width, height: size.height)
    }

    private static func savePNG(_ cgImage: CGImage) -> URL? {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = formatter.string(from: Date())
        let suffix = String(UUID().uuidString.prefix(4))
        let url = Inbox.folder.appendingPathComponent("Capture \(stamp) \(suffix).png")
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        do {
            try fm.createDirectory(at: Inbox.folder, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try (data as Data).write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url
        } catch {
            try? fm.removeItem(at: url)
            log.error("Could not save built-in capture: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    private static func writeImageToClipboard(_ cgImage: CGImage, fileURL: URL?) {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return }
        let item = NSPasteboardItem()
        item.setData(data as Data, forType: .png)
        if let fileURL {
            item.setString(fileURL.absoluteString, forType: .fileURL)
        }
        item.setData(Data(), forType: selfCopyType)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
    }
}
