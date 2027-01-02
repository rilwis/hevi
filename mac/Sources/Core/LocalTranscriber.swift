import AVFoundation

/// Speech to text on this Mac, with TinyASR. Vietnamese and English are two models and a recording
/// uses one of them, picked by a third, small model.
actor LocalTranscriber {
    static let shared = LocalTranscriber()

    /// English words often said inside Vietnamese sentences. The model favors them slightly: 10.0% wrong words
    /// instead of 11.8% on the 15 recordings of bench/. Keep the score low: the default one drops whole phrases.
    private static let hints = "file task link topic assign email Gmail pull request review code commit push merge plugin site domain server default post select builder developer dev comment constant filter block bounce thank you segment folder Git GitHub Slack Asana WordPress"

    private final class Models {
        let vietnamese, english, language: OpaquePointer

        init() throws {
            vietnamese = try Self.recognizer("vi.tzf")
            english = try Self.recognizer("en-ru-uk.tzf")
            let model = try Data(contentsOf: LocalModel.url("tinylid.bin")), vad = try Data(contentsOf: LocalModel.url("silero_vad.onnx"))
            guard let language = model.withUnsafeBytes({ tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) else {
                throw AppError(errorDescription: "Can’t read the language model.")
            }
            self.language = language
            _ = vad.withUnsafeBytes { tinylid_set_vad(language, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        }

        private static func recognizer(_ name: String) throws -> OpaquePointer {
            let model = try withError { tinyasr_load_file(LocalModel.url(name).path, LocalModel.url("silero_vad.onnx").path, $0, $1) }
            tinyasr_set_threads(model, fastCores)
            return model
        }

        deinit {
            tinyasr_free(vietnamese)
            tinyasr_free(english)
            tinylid_free(language)
        }
    }

    /// Mixing in the slow cores makes it slower.
    private static let fastCores: UInt32 = {
        var count: UInt32 = 0, size = MemoryLayout<UInt32>.size
        sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0)
        return max(count, 1)
    }()

    private static func withError(_ make: (UnsafeMutablePointer<CChar>, Int) -> OpaquePointer?) throws -> OpaquePointer {
        var message = [CChar](repeating: 0, count: 512)
        guard let object = make(&message, message.count) else { throw AppError(errorDescription: String(cString: message)) }
        return object
    }

    private var models: Models?
    private var unloading: Task<Void, Never>?

    /// Loads the models while the user speaks, and frees the memory after 10 minutes without use.
    @discardableResult
    private func load() throws -> Models {
        unloading?.cancel()
        unloading = Task {
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled { models = nil }
        }
        if let models { return models }
        let new = try Models()
        models = new
        return new
    }

    func warmUp() { _ = try? load() }

    func unload() {
        unloading?.cancel()
        models = nil
    }

    func transcribe(_ wav: URL) throws -> String {
        let samples = try Self.samples(wav)
        guard !samples.isEmpty else { return "" }
        // Hevi is always in the background, where macOS may slow it down.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Speech to text")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let models = try load()
        let isEnglish = Self.isEnglish(samples, models.language)
        let file = try Self.withError { tinyasr_file_new(isEnglish ? models.english : models.vietnamese, isEnglish ? "en" : "vi", 0, $0, $1) }
        defer { tinyasr_file_free(file) }
        if !isEnglish { tinyasr_file_set_context(file, Self.hints, nil, nil, 0.5) }
        tinyasr_file_push(file, samples, samples.count)
        tinyasr_file_finish(file)
        var words: [String] = []
        while let piece = tinyasr_file_next(file) { words += try Self.words(String(cString: piece)) }
        return words.joined(separator: " ")
    }

    static func words(_ json: String) throws -> [String] {
        struct Word: Decodable { let text: String }
        return try JSONDecoder().decode([Word].self, from: Data(json.utf8)).map(\.text)
    }

    /// Vietnamese unless it is clearly English: on short recordings a wrong "en" scored at most 0.08, a right one at least 0.16.
    private static func isEnglish(_ samples: [Float], _ model: OpaquePointer) -> Bool {
        var language = [CChar](repeating: 0, count: 32), probability: Float = 0
        return tinylid_detect(model, samples, samples.count, "vi,en", &language, language.count, &probability) == 1
            && String(cString: language) == "en" && probability >= 0.15
    }

    /// The app records 16 kHz mono, which is what the models need.
    static func samples(_ wav: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: wav)
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}
