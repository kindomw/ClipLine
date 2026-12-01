import AppKit

/// Offline fallback for video containers that the system media frameworks cannot decode.
enum VideoCompatibility {
    static func process(input: URL, output: [String]) -> Process? {
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "ClipLineMedia") else { return nil }
        let task = Process()
        task.executableURL = helper
        task.arguments = ["-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe", "-i", input.path,
                          "-map", "0:v:0"] + output
        task.standardError = FileHandle.nullDevice
        return task
    }

    static func thumbnail(_ url: URL, maxPixels: Int) -> NSImage? {
        guard let task = process(input: url, output: ["-an", "-frames:v", "1", "-vf",
            "scale=\(maxPixels):\(maxPixels):force_original_aspect_ratio=decrease",
            "-f", "image2pipe", "-c:v", "png", "pipe:1"]) else { return nil }
        let pipe = Pipe()
        task.standardOutput = pipe
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? NSImage(data: data) : nil
    }
}
