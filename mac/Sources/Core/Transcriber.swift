import Foundation

struct AppError: LocalizedError { let errorDescription: String? }

/// OpenAI keys start with "sk-", ElevenLabs keys with "sk_": one key field, no provider picker.
/// The models are the winners of the Vietnamese benchmark in bench/. win/src/logic.rs uses the same.
enum Transcriber {
    private static let openAIPrompt = "Tiếng Việt, có thể xen thuật ngữ tiếng Anh (commit, PR, plugin, email…); giữ nguyên chính tả tiếng Anh, dùng dấu câu và viết hoa đúng."

    private static func isOpenAI(_ key: String) -> Bool { key.hasPrefix("sk-") }

    static func host(_ key: String) -> URL {
        URL(string: isOpenAI(key) ? "https://api.openai.com" : "https://api.elevenlabs.io")!
    }

    static func request(key: String, wav: Data) -> (URLRequest, Data) {
        let openAI = isOpenAI(key)
        var request = URLRequest(url: host(key).appendingPathComponent(openAI ? "v1/audio/transcriptions" : "v1/speech-to-text"), timeoutInterval: 30)
        request.httpMethod = "POST"
        if openAI { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") } else { request.setValue(key, forHTTPHeaderField: "xi-api-key") }
        let fields = openAI ? ["model": "gpt-4o-mini-transcribe", "language": "vi", "prompt": openAIPrompt]
                            : ["model_id": "scribe_v1", "language_code": "vi", "tag_audio_events": "false"]
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (name, value) in fields {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        body += wav + Data("\r\n--\(boundary)--\r\n".utf8)
        return (request, body)
    }

    static func text(status: Int, data: Data) throws -> String {
        guard status == 200 else { throw AppError(errorDescription: "HTTP \(status): " + String(decoding: data.prefix(200), as: UTF8.self)) }
        struct Answer: Decodable { let text: String }
        return try JSONDecoder().decode(Answer.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func transcribe(_ wav: URL, key: String) async throws -> String {
        let (request, body) = request(key: key, wav: try Data(contentsOf: wav))
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        return try text(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
    }

    /// Opens the TLS connection while the user speaks; URLSession reuses it for the upload.
    static func warmUp(_ key: String) {
        var request = URLRequest(url: host(key))
        request.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: request).resume()
    }
}
