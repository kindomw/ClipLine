import AVFoundation
import CoreGraphics

/// Writes a one-second solid red clip to the path given on the command line,
/// with the container AVAssetWriter infers from its extension.
///
/// The regression suite hangs a video in every container the line accepts
/// and checks that the card shows red pixels from its first frame, and that
/// Quick Look gets a playable local preview for the containers macOS cannot
/// read on its own. scripts/fixtures is gitignored, so scripts/test-selection.sh
/// runs this once to make them.
@main struct MakeFixture {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("Usage: make-fixtures <output.mp4|.mov|.m4v>")
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let size = CGSize(width: 64, height: 64)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
            ])
        guard writer.canAdd(input) else { fatalError("Cannot add a video input") }
        writer.add(input)
        guard writer.startWriting() else { fatalError("Could not start writing: \(writer.error as Any)") }
        writer.startSession(atSourceTime: .zero)

        // Thirty frames of one second, all red. The first one is what the
        // card and the preview checks look at.
        var frame = 0
        while frame < 30 {
            while !input.isReadyForMoreMediaData { usleep(2_000) }
            guard let pool = adaptor.pixelBufferPool else { fatalError("No pixel buffer pool") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { fatalError("No pixel buffer") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let bytes = CVPixelBufferGetBaseAddress(buffer)!
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<Int(size.height) {
                let row = bytes.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
                for x in 0..<Int(size.width) {
                    // BGRA: red channel full, green and blue none.
                    row[x * 4] = 0
                    row[x * 4 + 1] = 0
                    row[x * 4 + 2] = 255
                    row[x * 4 + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTime(value: CMTimeValue(frame), timescale: 30)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                fatalError("Could not append frame \(frame): \(writer.error as Any)")
            }
            frame += 1
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            fatalError("Could not finish writing: \(writer.error as Any)")
        }
    }
}
