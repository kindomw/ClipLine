import AppKit
import Quartz
import AVFoundation

/// A quick look at a photo without opening it: the same Quick Look window
/// Finder shows. Space with the pointer on a photo, a force click, or Quick
/// Look from its menu. The arrow keys go through the rest of the line, and
/// Space or Escape closes it.
///
/// The line never takes the keyboard from the app you are in: Space is only
/// borrowed while the pointer rests on a photo, and the window takes the
/// keyboard once it is open.
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()

    private var urls: [URL] = []

    private var inspection: Task<Void, Never>?
    private var converting: Process?
    private var requested: URL?
    private var movie: URL?
    private var directory: URL?

    private func clearMovie() {
        inspection?.cancel()
        inspection = nil
        if let converting, converting.isRunning { converting.terminate() }
        converting = nil
        requested = nil
        movie = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    private func previewURL(_ url: URL, panel: QLPreviewPanel) -> URL {
        if requested == url { return movie ?? url }
        clearMovie()
        guard isRecording(url) else { return url }
        requested = url
        inspection = Task { [weak self, weak panel] in
            if !["mkv", "avi"].contains(url.pathExtension.lowercased()),
               (try? await AVURLAsset(url: url).load(.isPlayable)) == true { return }
            guard !Task.isCancelled, let self, let panel, self.requested == url else { return }
            self.prepareMovie(url, panel: panel)
        }
        return url
    }

    private func prepareMovie(_ url: URL, panel: QLPreviewPanel) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClipLine-Video-" + UUID().uuidString)
        let destination = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent).appendingPathExtension("mp4")
        guard let process = VideoCompatibility.process(input: url, output: [
            "-map", "0:a:0?", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-pix_fmt", "yuv420p",
            "-b:v", "4M", "-c:a", "aac", destination.path
        ]) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            directory = folder
            converting = process
            process.terminationHandler = { [weak self, weak panel] finished in
                DispatchQueue.main.async {
                    guard let self, self.converting === finished else { return }
                    self.converting = nil
                    if finished.terminationStatus == 0 {
                        self.movie = destination
                        let index = panel?.currentPreviewItemIndex
                        panel?.reloadData()
                        if let index { panel?.currentPreviewItemIndex = index }
                    }
                }
            }
            try process.run()
        } catch { clearMovie() }
    }

    func show(_ urls: [URL], at index: Int) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        NSApp.activate(ignoringOtherApps: true)
        // Quick Look asks the responder chain who controls it; with no
        // window of ours that is the app delegate, which hands it to us.
        panel.updateController()
        panel.reloadData()
        panel.currentPreviewItemIndex = index
        panel.makeKeyAndOrderFront(nil)
    }

    func take(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    func windowWillClose(_ notification: Notification) { clearMovie() }

    func release(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        clearMovie()
        urls = []
    }

    // MARK: QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { urls.indices.contains(index) ? previewURL(urls[index], panel: panel) as NSURL : nil }
    }

    // MARK: QLPreviewPanelDelegate

    /// Left and right go to the photo before or after it on the line.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, let panel else { return false }
        let step: Int
        switch Int(event.keyCode) {
        case 123: step = -1 // left arrow
        case 124: step = 1 // right arrow
        default: return false
        }
        return MainActor.assumeIsolated {
            let next = panel.currentPreviewItemIndex + step
            guard urls.indices.contains(next) else { return true }
            panel.currentPreviewItemIndex = next
            return true
        }
    }
}
