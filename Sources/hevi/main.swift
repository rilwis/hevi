import AppKit
import AVFoundation
import Security

// Winners of the Vietnamese benchmark in bench/ for each provider.
let elevenModel = "scribe_v1", openAIModel = "gpt-4o-mini-transcribe"
let openAIPrompt = "Tiếng Việt, có thể xen thuật ngữ tiếng Anh (commit, PR, plugin, email…); giữ nguyên chính tả tiếng Anh, dùng dấu câu và viết hoa đúng."
let rightOptionKeyCode: UInt16 = 61, rightOptionMask: UInt = 0x40  // NX_DEVICERALTKEYMASK
let tmp = FileManager.default.temporaryDirectory
let currentWav = tmp.appendingPathComponent("hevi-current.wav"), lastWav = tmp.appendingPathComponent("hevi-last.wav")

enum Keychain {
    static let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                      kSecAttrService as String: "hevi", kSecAttrAccount as String: "api-key"]
    static func get() -> String? {
        var q = base; q[kSecReturnData as String] = true
        var r: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ v: String) {
        SecItemDelete(base as CFDictionary)
        var a = base; a[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(a as CFDictionary, nil)
    }
}

struct APIError: LocalizedError { let errorDescription: String? }

// OpenAI keys start with "sk-", ElevenLabs keys with "sk_": one key field, no provider picker.
func transcribe(_ wav: URL, key: String) async throws -> String {
    let openAI = key.hasPrefix("sk-")
    var req = URLRequest(url: URL(string: openAI ? "https://api.openai.com/v1/audio/transcriptions"
                                                 : "https://api.elevenlabs.io/v1/speech-to-text")!, timeoutInterval: 30)
    req.httpMethod = "POST"
    if openAI { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") } else { req.setValue(key, forHTTPHeaderField: "xi-api-key") }
    let fields = openAI ? ["model": openAIModel, "language": "vi", "prompt": openAIPrompt]
                        : ["model_id": elevenModel, "language_code": "vi", "tag_audio_events": "false"]
    let b = UUID().uuidString
    req.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
    var body = Data()
    for (k, v) in fields {
        body += Data("--\(b)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8)
    }
    body += Data("--\(b)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
    body += try Data(contentsOf: wav) + Data("\r\n--\(b)--\r\n".utf8)
    let (data, resp) = try await URLSession.shared.upload(for: req, from: body)
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
        throw APIError(errorDescription: "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0): " + String(decoding: data.prefix(200), as: UTF8.self))
    }
    struct R: Decodable { let text: String }
    return try JSONDecoder().decode(R.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
}

// Paste via clipboard, then put the user's clipboard back (unless something else changed it meanwhile).
func insert(_ text: String) {
    let pb = NSPasteboard.general
    let saved = (pb.pasteboardItems ?? []).map { item -> NSPasteboardItem in
        let copy = NSPasteboardItem()
        for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
        return copy
    }
    pb.clearContents()
    pb.setString(text, forType: .string)
    let ours = pb.changeCount
    let src = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: down)  // 9 = V
        e?.flags = .maskCommand
        e?.post(tap: .cghidEventTap)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        guard pb.changeCount == ours else { return }
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }
}

@MainActor
final class App: NSObject, NSApplicationDelegate {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let errorItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    var hotkey = Hotkey()
    var recorder: AVAudioRecorder?

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        errorItem.isHidden = true
        menu.addItem(errorItem)
        menu.addItem(withTitle: "Thử lại bản ghi cuối", action: #selector(retry), keyEquivalent: "")
        menu.addItem(withTitle: "Nhập API key…", action: #selector(askKey), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Thoát Hevi", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        status.menu = menu
        setIcon("mic")

        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        if Keychain.get() == nil { askKey() }
        waitForAccessibility()
    }

    // Global key monitors only work once Accessibility is granted, so install them after that.
    func waitForAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(opts) { return installMonitors() }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
            guard AXIsProcessTrusted() else { return }
            t.invalidate()
            MainActor.assumeIsolated { self.installMonitors() }
        }
    }

    func installMonitors() {
        NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { e in
            MainActor.assumeIsolated { self.handle(e) }
        }
    }

    func handle(_ e: NSEvent) {
        let action: HotkeyAction
        if e.type == .keyDown {
            action = hotkey.otherKey()
        } else if e.keyCode == rightOptionKeyCode {
            let down = e.modifierFlags.rawValue & rightOptionMask != 0
            action = down ? hotkey.down(e.timestamp) : hotkey.up(e.timestamp)
        } else { return }
        switch action {
        case .none: break
        case .start: start()
        case .cancel: recorder?.stop(); recorder = nil; setIcon("mic")
        case .finish: finish()
        }
    }

    func start() {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        do {
            recorder = try AVAudioRecorder(url: currentWav, settings: settings)
            guard recorder?.record() == true else { throw APIError(errorDescription: "Không ghi âm được — kiểm tra quyền Microphone") }
            NSSound(named: "Tink")?.play()
            // Open the TLS connection while the user speaks; URLSession reuses it for the upload.
            let host = Keychain.get()?.hasPrefix("sk-") == true ? "https://api.openai.com" : "https://api.elevenlabs.io"
            var warm = URLRequest(url: URL(string: host)!)
            warm.httpMethod = "HEAD"
            URLSession.shared.dataTask(with: warm).resume()
            setIcon("mic.fill", tint: .systemRed)
        } catch { fail(error) }
    }

    func finish() {
        recorder?.stop(); recorder = nil
        NSSound(named: "Pop")?.play()
        try? FileManager.default.removeItem(at: lastWav)
        try? FileManager.default.moveItem(at: currentWav, to: lastWav)
        send()
    }

    @objc func retry() { send() }

    func send() {
        guard let key = Keychain.get() else { return askKey() }
        guard FileManager.default.fileExists(atPath: lastWav.path) else { return }
        setIcon("ellipsis.circle")
        Task {
            do {
                let text = try await transcribe(lastWav, key: key)
                if !text.isEmpty { insert(text) }
                errorItem.isHidden = true
                setIcon("mic")
            } catch { fail(error) }
        }
    }

    func fail(_ error: Error) {
        NSSound(named: "Basso")?.play()
        errorItem.title = "Lỗi: " + error.localizedDescription.prefix(80)
        errorItem.isHidden = false
        setIcon("exclamationmark.triangle")
    }

    @objc func askKey() {
        let alert = NSAlert()
        alert.messageText = "API key OpenAI hoặc ElevenLabs"
        alert.informativeText = "Dán key OpenAI (platform.openai.com/api-keys) hoặc ElevenLabs (elevenlabs.io → Developers → API Keys). Hevi tự nhận ra loại key."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Lưu")
        alert.addButton(withTitle: "Huỷ")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { Keychain.set(key) }
    }

    func setIcon(_ symbol: String, tint: NSColor? = nil) {
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Hevi")
        status.button?.contentTintColor = tint
    }
}

if CommandLine.arguments.contains("--selftest") { Hotkey.selfTest(); exit(0) }
// Debug: HEVI_KEY=... hevi --transcribe file.wav
if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), i + 1 < CommandLine.arguments.count {
    let file = URL(fileURLWithPath: CommandLine.arguments[i + 1]), key = ProcessInfo.processInfo.environment["HEVI_KEY"] ?? ""
    Task {
        do { print(try await transcribe(file, key: key)) } catch { print("ERROR", error.localizedDescription) }
        exit(0)
    }
    dispatchMain()
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
