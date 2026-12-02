import AVFoundation
import Foundation

/// Synthesizes and plays a short 61ms "Plop" bubble sound (480Hz -> 960Hz sine sweep)
/// when a new text, link, or color note is captured into the notes channel.
enum NoteCaptureSound {
    private static let offKey = "noteCaptureSoundOff"
    private static let queue = DispatchQueue(label: "local.clipline.note-plop", qos: .userInitiated)

    static var isEnabled: Bool {
        get { !UserDefaults.standard.bool(forKey: offKey) }
        set { UserDefaults.standard.set(!newValue, forKey: offKey) }
    }

    static func play() {
        guard isEnabled else { return }
        queue.async { Player.shared.play() }
    }

    private final class Player {
        static let shared = Player()

        private var engine: AVAudioEngine?
        private var playerNode: AVAudioPlayerNode?
        private var buffer: AVAudioPCMBuffer?

        func play() {
            if buffer == nil {
                buffer = loadCustomBuffer() ?? synthesizePlopBuffer()
            }
            guard let buffer else { return }

            if engine == nil {
                let eng = AVAudioEngine()
                let node = AVAudioPlayerNode()
                eng.attach(node)
                eng.connect(node, to: eng.mainMixerNode, format: buffer.format)
                engine = eng
                playerNode = node
            }

            guard let engine, let playerNode else { return }
            if !engine.isRunning {
                do {
                    try engine.start()
                } catch {
                    return
                }
            }
            if !playerNode.isPlaying {
                playerNode.play()
            }
            playerNode.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        }

        private func loadCustomBuffer() -> AVAudioPCMBuffer? {
            guard let url = Bundle.main.url(forResource: "plop", withExtension: "wav"),
                  let file = try? AVAudioFile(forReading: url) else { return nil }
            let frameCount = AVAudioFrameCount(file.length)
            guard frameCount > 0,
                  let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
                return nil
            }
            do {
                try file.read(into: buf)
                return buf
            } catch {
                return nil
            }
        }

        /// 61ms pure sine sweep from 480Hz to 960Hz with smooth attack/decay envelope.
        private func synthesizePlopBuffer() -> AVAudioPCMBuffer? {
            let sampleRate = 44_100.0
            let duration = 0.061
            let frameCount = AVAudioFrameCount((sampleRate * duration).rounded())
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
                  let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
                  let samples = buf.floatChannelData?[0] else {
                return nil
            }
            buf.frameLength = frameCount

            let fStart = 480.0
            let fEnd = 960.0
            let attackTime = 0.004
            let peakGain = 0.22
            var phase = 0.0

            for i in 0..<Int(frameCount) {
                let t = Double(i) / sampleRate
                let progress = t / duration
                let freq = fStart * pow(fEnd / fStart, progress)
                phase += 2.0 * .pi * freq / sampleRate

                let attack = t < attackTime ? sin((t / attackTime) * (.pi / 2.0)) : 1.0
                let decay = pow(max(0.0, 1.0 - progress), 1.55)
                samples[i] = Float(sin(phase) * attack * decay * peakGain)
            }
            return buf
        }
    }
}
