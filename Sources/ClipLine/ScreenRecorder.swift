import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI

@MainActor
private final class RecordingHUDState: ObservableObject {
    @Published var elapsedSeconds: Int = 0
    @Published var isPaused: Bool = false

    var formattedDuration: String {
        let m = elapsedSeconds / 60
        let s = elapsedSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }
}

/// Native ScreenCaptureKit + AVAssetWriter H.264 60fps screen recorder with click-through red border,
/// frosted floating control HUD (timer / pause / stop), and direct Clothesline delivery.
@MainActor
final class ScreenRecorder: NSObject {
    static let shared = ScreenRecorder()

    private(set) var isRecording = false
    var onRecorded: ((URL, NSImage?) -> Void)?
    var onStateChanged: ((Bool) -> Void)?

    private var stream: SCStream?
    private var writer: StreamWriter?
    private var initialCover: NSImage?
    private var borderWindow: NSWindow?
    private var controlPanel: NSPanel?
    private var hudState = RecordingHUDState()
    private var durationTimer: Timer?
    private var isStopping = false

    func start(screen: NSScreen, rectInScreen: CGRect, captureSystemAudio: Bool, captureMicrophone: Bool,
               initialCover: NSImage? = nil) {
        guard !isRecording, !isStopping else { return }
        guard CaptureEngine.shared.ensureScreenCapturePermission() else { return }

        // Write into a temporary staging file first so folder watchers never pick up an incomplete MP4
        // before AVAssetWriter.finishWriting flushes the moov atom to disk.
        let stagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipLine-Rec-\(UUID().uuidString).mp4")
        let finalURL = Self.makeOutputURL()
        let scale = screen.backingScaleFactor
        let pixelW = max(16, (Int((rectInScreen.width * scale).rounded()) / 2) * 2)
        let pixelH = max(16, (Int((rectInScreen.height * scale).rounded()) / 2) * 2)

        isRecording = true
        self.initialCover = initialCover
        hudState.elapsedSeconds = 0
        hudState.isPaused = false
        onStateChanged?(true)

        showBorderWindow(around: rectInScreen)
        showControlPanel(near: rectInScreen, on: screen)

        let borderWinID = borderWindow.map { CGWindowID($0.windowNumber) }
        let controlWinID = controlPanel.map { CGWindowID($0.windowNumber) }

        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                      let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw NSError(domain: "ClipLine.ScreenRecorder", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Display not found"])
                }

                let excluded = content.windows.filter { win in
                    win.windowID == borderWinID || win.windowID == controlWinID
                }
                let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)

                let config = SCStreamConfiguration()
                let localX = rectInScreen.minX - screen.frame.minX
                let localY = screen.frame.maxY - rectInScreen.maxY
                config.sourceRect = CGRect(x: localX, y: localY, width: rectInScreen.width, height: rectInScreen.height)
                config.width = pixelW
                config.height = pixelH
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.queueDepth = 6
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.scalesToFit = false
                config.capturesAudio = captureSystemAudio
                if captureSystemAudio {
                    config.sampleRate = 48_000
                    config.channelCount = 2
                }
                var enableMic = false
                if #available(macOS 15.0, *), captureMicrophone {
                    config.captureMicrophone = true
                    enableMic = true
                }

                let hasAudio = captureSystemAudio || enableMic
                let streamWriter = try StreamWriter(stagingURL: stagingURL, finalURL: finalURL,
                                                    width: pixelW, height: pixelH, hasAudio: hasAudio)
                streamWriter.onStreamError = { [weak self] in
                    Task { @MainActor in
                        self?.stop()
                    }
                }

                let scStream = SCStream(filter: filter, configuration: config, delegate: streamWriter)
                try scStream.addStreamOutput(streamWriter, type: .screen, sampleHandlerQueue: streamWriter.queue)
                if captureSystemAudio {
                    try scStream.addStreamOutput(streamWriter, type: .audio, sampleHandlerQueue: streamWriter.queue)
                }
                if #available(macOS 15.0, *), enableMic {
                    try scStream.addStreamOutput(streamWriter, type: .microphone, sampleHandlerQueue: streamWriter.queue)
                }

                try await scStream.startCapture()
                self.writer = streamWriter
                self.stream = scStream
                self.startTimer()
            } catch {
                log.error("Screen recording failed to start: \(error.localizedDescription, privacy: .public)")
                self.cleanupWindowsAndState()
                NSSound.beep()
            }
        }
    }

    func togglePause() {
        guard isRecording, !isStopping else { return }
        let nextPaused = !hudState.isPaused
        hudState.isPaused = nextPaused
        writer?.setPaused(nextPaused)
    }

    func stop() {
        guard isRecording, !isStopping else { return }
        isStopping = true
        durationTimer?.invalidate()
        durationTimer = nil

        let activeStream = stream
        let activeWriter = writer
        let cover = initialCover
        stream = nil
        writer = nil
        initialCover = nil
        closeOverlayWindows()

        Task {
            if let activeStream {
                try? await activeStream.stopCapture()
            }
            let finishedURL: URL?
            if let activeWriter {
                finishedURL = await activeWriter.finish()
            } else {
                finishedURL = nil
            }
            self.isRecording = false
            self.isStopping = false
            self.onStateChanged?(false)
            if let url = finishedURL {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                self.onRecorded?(url, cover)
            }
        }
    }

    // MARK: - Timer & Windows

    private func startTimer() {
        durationTimer?.invalidate()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.hudState.isPaused else { return }
                self.hudState.elapsedSeconds += 1
            }
        }
    }

    private func cleanupWindowsAndState() {
        durationTimer?.invalidate()
        durationTimer = nil
        closeOverlayWindows()
        stream = nil
        writer = nil
        isRecording = false
        isStopping = false
        onStateChanged?(false)
    }

    private func closeOverlayWindows() {
        borderWindow?.orderOut(nil)
        borderWindow?.close()
        borderWindow = nil
        controlPanel?.orderOut(nil)
        controlPanel?.close()
        controlPanel = nil
    }

    private func showBorderWindow(around rect: CGRect) {
        // Place the 2pt red border outside the capture rect so it never bleeds into the video.
        let frame = rect.insetBy(dx: -3, dy: -3)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isReleasedWhenClosed = false
        win.contentView = RecordingBorderView(frame: NSRect(origin: .zero, size: frame.size))
        win.orderFrontRegardless()
        borderWindow = win
    }

    private func showControlPanel(near rect: CGRect, on screen: NSScreen) {
        let hudView = RecordingControlHUDView(
            state: hudState,
            onTogglePause: { [weak self] in self?.togglePause() },
            onStop: { [weak self] in self?.stop() }
        )
        let host = NSHostingView(rootView: hudView)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize

        let vf = screen.visibleFrame
        let gap: CGFloat = 12
        var x = rect.midX - size.width / 2
        x = min(max(vf.minX + 12, x), vf.maxX - size.width - 12)

        var y = rect.minY - size.height - gap
        if y < vf.minY + 12 {
            let above = rect.maxY + gap
            y = (above + size.height <= vf.maxY - 12) ? above : (vf.maxY - size.height - 16)
        }

        let panel = NSPanel(
            contentRect: NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        panel.orderFrontRegardless()
        controlPanel = panel
    }

    private static func makeOutputURL() -> URL {
        let dir = Inbox.folder ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Recording \(fmt.string(from: Date()))"
        var url = dir.appendingPathComponent("\(base).mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).mp4")
            n += 1
        }
        return url
    }
}

// MARK: - Click-Through Red Recording Frame

private final class RecordingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let inset = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = CGPath(roundedRect: inset, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(2.0)
        ctx.addPath(path)
        ctx.strokePath()
    }
}

// MARK: - Floating Frosted Control Bar

private struct RecordingControlHUDView: View {
    @ObservedObject var state: RecordingHUDState
    @ObservedObject private var localization = AppLocalization.shared
    let onTogglePause: () -> Void
    let onStop: () -> Void

    var body: some View {
        let _ = localization.revision
        HStack(spacing: 10) {
            Circle()
                .fill(state.isPaused ? Color.orange : Color(nsColor: .systemRed))
                .frame(width: 8, height: 8)

            Text(state.formattedDuration)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(minWidth: 46, alignment: .leading)

            Divider().frame(height: 16)

            Button(action: onTogglePause) {
                Image(systemName: state.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 24)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(state.isPaused ? L("Resume") : L("Pause"))

            Button(action: onStop) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                    Text(L("Stop Recording"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(nsColor: .systemRed), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(L("Stop Recording"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
        .preferredColorScheme(.dark)
    }
}

// MARK: - AVAssetWriter Stream Consumer

private final class StreamWriter: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.clipline.screenrecorder.writer", qos: .userInitiated)
    var onStreamError: (() -> Void)?

    private let stagingURL: URL
    private let finalURL: URL
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?

    private var sessionStarted = false
    private var wroteAnyFrame = false
    private var isFinished = false

    private var isPaused = false
    private var pauseStartPTS: CMTime?
    private var totalPausedDuration: CMTime = .zero
    private var lastVideoPTS: CMTime?

    init(stagingURL: URL, finalURL: URL, width: Int, height: Int, hasAudio: Bool) throws {
        self.stagingURL = stagingURL
        self.finalURL = finalURL
        self.assetWriter = try AVAssetWriter(outputURL: stagingURL, fileType: .mp4)

        let bitRate = max(4_000_000, min(20_000_000, width * height * 8))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        if assetWriter.canAdd(vInput) {
            assetWriter.add(vInput)
        }
        self.videoInput = vInput

        if hasAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(aInput) {
                assetWriter.add(aInput)
                self.audioInput = aInput
            } else {
                self.audioInput = nil
            }
        } else {
            self.audioInput = nil
        }

        super.init()
    }

    func setPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, !self.isFinished else { return }
            self.isPaused = paused
            if !paused, let pauseStart = self.pauseStartPTS, let last = self.lastVideoPTS {
                // Will accumulate exact delta when next video frame arrives.
                _ = pauseStart
                _ = last
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isFinished, CMSampleBufferDataIsReady(sampleBuffer) else { return }

        switch type {
        case .screen:
            handleVideoSample(sampleBuffer)
        case .audio:
            handleAudioSample(sampleBuffer)
        default:
            if #available(macOS 15.0, *), type == .microphone {
                handleAudioSample(sampleBuffer)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("SCStream stopped with error: \(error.localizedDescription, privacy: .public)")
        onStreamError?()
    }

    private func handleVideoSample(_ sampleBuffer: CMSampleBuffer) {
        // Skip idle/blank SCStream frames.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid else { return }

        if isPaused {
            if pauseStartPTS == nil {
                pauseStartPTS = rawPTS
            }
            return
        }

        if let pauseStart = pauseStartPTS {
            let delta = CMTimeSubtract(rawPTS, pauseStart)
            if delta.isValid && CMTimeCompare(delta, .zero) > 0 {
                totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
            }
            pauseStartPTS = nil
        }

        let adjusted = adjustedSampleBuffer(sampleBuffer, offset: totalPausedDuration) ?? sampleBuffer
        let pts = CMSampleBufferGetPresentationTimeStamp(adjusted)

        if !sessionStarted {
            guard assetWriter.startWriting() else { return }
            assetWriter.startSession(atSourceTime: pts)
            sessionStarted = true
        }

        if videoInput.isReadyForMoreMediaData {
            if videoInput.append(adjusted) {
                wroteAnyFrame = true
                lastVideoPTS = pts
            }
        }
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard sessionStarted, !isPaused, let audioInput, audioInput.isReadyForMoreMediaData else { return }
        let adjusted = adjustedSampleBuffer(sampleBuffer, offset: totalPausedDuration) ?? sampleBuffer
        audioInput.append(adjusted)
    }

    private func adjustedSampleBuffer(_ sample: CMSampleBuffer, offset: CMTime) -> CMSampleBuffer? {
        guard CMTimeCompare(offset, .zero) > 0 else { return sample }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return sample }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: Int(count))
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count)
        for i in 0..<timings.count {
            if timings[i].presentationTimeStamp.isValid {
                timings[i].presentationTimeStamp = CMTimeSubtract(timings[i].presentationTimeStamp, offset)
            }
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = CMTimeSubtract(timings[i].decodeTimeStamp, offset)
            }
        }
        var copy: CMSampleBuffer?
        let err = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sample,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timings,
            sampleBufferOut: &copy
        )
        return err == noErr ? copy : nil
    }

    func finish() async -> URL? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, !self.isFinished else {
                    continuation.resume(returning: nil)
                    return
                }
                self.isFinished = true
                guard self.sessionStarted, self.wroteAnyFrame else {
                    self.assetWriter.cancelWriting()
                    try? FileManager.default.removeItem(at: self.stagingURL)
                    continuation.resume(returning: nil)
                    return
                }
                self.videoInput.markAsFinished()
                self.audioInput?.markAsFinished()
                self.assetWriter.finishWriting {
                    if self.assetWriter.status == .completed {
                        do {
                            if FileManager.default.fileExists(atPath: self.finalURL.path) {
                                try FileManager.default.removeItem(at: self.finalURL)
                            }
                            try FileManager.default.moveItem(at: self.stagingURL, to: self.finalURL)
                            continuation.resume(returning: self.finalURL)
                        } catch {
                            continuation.resume(returning: self.stagingURL)
                        }
                    } else {
                        try? FileManager.default.removeItem(at: self.stagingURL)
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }
}
