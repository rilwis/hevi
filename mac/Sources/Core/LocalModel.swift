import CryptoKit
import Foundation

/// The TinyASR files, downloaded from Telegram's Hugging Face page only when the user wants them.
enum LocalModel {
    struct File { let name: String, size: Int64, sha256: String }

    /// Sizes and hashes of the compressed downloads, pinned to one revision: a changed file is refused.
    private static let page = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/e536ec4abc61625b162a37275b9bdb6b23c1cc5d/models/"
    private static let files = [
        File(name: "silero_vad.onnx", size: 1_936_861, sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"),
        File(name: "tinylid.bin", size: 3_877_996, sha256: "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"),
        File(name: "en-ru-uk.tzf", size: 33_400_935, sha256: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
        File(name: "vi.tzf", size: 36_794_068, sha256: "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe"),
    ]
    static let megabytes = Int(files.map(\.size).reduce(0, +) / 1_000_000)

    /// Use a new folder name when the files change, so an updated app doesn't load old ones.
    private static let folder = URL.applicationSupportDirectory.appending(path: "Hevi/tinyasr-10")

    static func url(_ name: String) -> URL { folder.appending(path: name) }

    private static func exists(_ file: File) -> Bool { FileManager.default.fileExists(atPath: url(file.name).path) }

    static var isInstalled: Bool { files.allSatisfy(exists) }

    static func remove() throws { try FileManager.default.removeItem(at: folder) }

    /// Skips the files that an earlier, interrupted download already finished.
    static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Downloading the speech model")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let total = Double(files.map(\.size).reduce(0, +))
        var done: Int64 = 0
        for file in files {
            let before = done
            if !exists(file) { try await download(file) { progress(Double(before + $0) / total) } }
            done += file.size
            progress(Double(done) / total)
        }
    }

    private static func download(_ file: File, received: @escaping @Sendable (Int64) -> Void) async throws {
        let (archive, response) = try await URLSession.shared.download(from: URL(string: page + file.name + ".gz")!, delegate: Progress(received))
        defer { try? FileManager.default.removeItem(at: archive) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppError(errorDescription: "Download failed (HTTP \(status)).") }
        guard try matches(archive, file.sha256) else { throw AppError(errorDescription: "The downloaded file is damaged. Try again.") }
        // Unpacked next to its final place, then moved, so a half-written file is never used.
        let temp = url(file.name + ".part")
        try unpack(archive, to: temp)
        try FileManager.default.moveItem(at: temp, to: url(file.name))
    }

    static func matches(_ file: URL, _ sha256: String) throws -> Bool {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined() == sha256
    }

    static func unpack(_ archive: URL, to file: URL) throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let gunzip = Process()
        gunzip.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        gunzip.arguments = ["-c"]
        gunzip.standardInput = try FileHandle(forReadingFrom: archive)
        gunzip.standardOutput = try FileHandle(forWritingTo: file)
        gunzip.standardError = FileHandle.nullDevice
        try gunzip.run()
        gunzip.waitUntilExit()
        guard gunzip.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: file)
            throw AppError(errorDescription: "Can’t unpack the model. Is the disk full?")
        }
    }

    private final class Progress: NSObject, URLSessionTaskDelegate {
        private let received: @Sendable (Int64) -> Void
        private var observation: NSKeyValueObservation?

        init(_ received: @escaping @Sendable (Int64) -> Void) { self.received = received }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.observe(\.countOfBytesReceived) { [received] task, _ in received(task.countOfBytesReceived) }
        }
    }
}
