import AppKit
import AVFoundation

private let rightOptionKeyCode: UInt16 = 61, rightOptionMask: UInt = 0x40  // NX_DEVICERALTKEYMASK

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let errorItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// Only shown when an update couldn't be installed automatically.
    private let updateItem = NSMenuItem(title: "", action: #selector(update), keyEquivalent: "")
    private let localItem = NSMenuItem(title: "On This Mac (Free)", action: #selector(useLocal), keyEquivalent: "")
    private let cloudItem = NSMenuItem(title: "Cloud (OpenAI or ElevenLabs)", action: #selector(useCloud), keyEquivalent: "")
    private let removeItem = NSMenuItem(title: "Delete Downloaded Model", action: #selector(removeModel), keyEquivalent: "")
    private let modelWindow = ModelWindow()
    private let updater = Updater()
    private var isUpdating = false
    private var hotkey = Hotkey()
    private var recorder: AVAudioRecorder?
    private var pending = 0
    private var lastUsed = Date.distantPast
    private let currentWav = FileManager.default.temporaryDirectory.appendingPathComponent("hevi-current.wav")
    private let lastWav = FileManager.default.temporaryDirectory.appendingPathComponent("hevi-last.wav")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = editMenu()
        let engines = NSMenu()
        for item in [
            localItem,
            cloudItem,
            .separator(),
            NSMenuItem(title: "API Key…", action: #selector(askKey), keyEquivalent: ""),
            removeItem,
        ] { engines.addItem(item) }
        let engineItem = NSMenuItem(title: "Speech Recognition", action: nil, keyEquivalent: "")
        engineItem.submenu = engines
        let menu = NSMenu()
        for item in [
            errorItem,
            updateItem,
            NSMenuItem(title: "Retry Last Recording", action: #selector(retry), keyEquivalent: ""),
            engineItem,
            .separator(),
            NSMenuItem(title: "About Hevi", action: #selector(showAbout), keyEquivalent: ""),
            NSMenuItem(title: "Quit Hevi", action: #selector(NSApplication.terminate), keyEquivalent: "q"),
        ] { menu.addItem(item) }
        errorItem.isHidden = true
        status.menu = menu
        setIcon("mic")
        refreshEngine()

        updater.onChange = { [weak self] in self?.refreshUpdate() }
        // The updater looks once a minute, so count the last minute too: a short dictation must not go unnoticed.
        updater.isBusy = { [weak self] in
            guard let self else { return false }
            return recorder != nil || pending > 0 || isUpdating || modelWindow.isDownloading || NSApp.modalWindow != nil || Date().timeIntervalSince(lastUsed) < 90
        }
        updater.start()
        refreshUpdate()

        // An update restarts the app while nobody is looking: don't open windows then.
        if !CommandLine.arguments.contains(Updater.backgroundFlag) {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            if Engine.current == nil { chooseEngine() }
        }
        waitForAccessibility()
    }

    func applicationWillTerminate(_ notification: Notification) { updater.finish() }

    // Hotkey

    /// Global key monitors only work once Accessibility is granted, so install them after that.
    private func waitForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) { return installMonitors() }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            MainActor.assumeIsolated { self.installMonitors() }
        }
    }

    private func installMonitors() {
        NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            MainActor.assumeIsolated { self.handle(event) }
        }
    }

    private func handle(_ event: NSEvent) {
        let action: HotkeyAction
        if event.type == .keyDown {
            action = hotkey.otherKey()
        } else if event.keyCode == rightOptionKeyCode {
            let down = event.modifierFlags.rawValue & rightOptionMask != 0
            action = down ? hotkey.down(event.timestamp) : hotkey.up(event.timestamp)
        } else { return }
        switch action {
        case .none: break
        case .start: start()
        case .cancel: recorder?.stop(); recorder = nil; setIcon("mic")
        case .finish: finish()
        }
    }

    // Recording

    private func start() {
        lastUsed = Date()
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ]
        do {
            recorder = try AVAudioRecorder(url: currentWav, settings: settings)
            guard recorder?.record() == true else { throw AppError(errorDescription: "Can’t record. Check the Microphone permission.") }
            NSSound(named: "Tink")?.play()
            switch Engine.current {
            case .local: if LocalModel.isInstalled { Task { await LocalTranscriber.shared.warmUp() } }
            case .cloud: if let key = Keychain.get() { Transcriber.warmUp(key) }
            case nil: break
            }
            setIcon("mic.fill", tint: .systemRed)
        } catch {
            recorder = nil
            fail(error)
        }
    }

    private func finish() {
        recorder?.stop()
        recorder = nil
        NSSound(named: "Pop")?.play()
        try? FileManager.default.removeItem(at: lastWav)
        try? FileManager.default.moveItem(at: currentWav, to: lastWav)
        send()
    }

    @objc private func retry() { send() }

    private func send() {
        // Nothing is ready: ask, and the recording waits for Retry Last Recording.
        setIcon("mic")
        guard let engine = Engine.current else { return chooseEngine() }
        let key = engine == .cloud ? Keychain.get() : nil
        if engine == .cloud, key == nil { return askKey() }
        if engine == .local, !LocalModel.isInstalled { return useLocal() }
        guard FileManager.default.fileExists(atPath: lastWav.path) else { return }
        lastUsed = Date()
        pending += 1
        setIcon("ellipsis.circle")
        Task {
            defer { pending -= 1 }
            do {
                let text = if let key { try await Transcriber.transcribe(lastWav, key: key) } else { try await LocalTranscriber.shared.transcribe(lastWav) }
                if !text.isEmpty { paste(text) }
                errorItem.isHidden = true
                setIcon("mic")
            } catch { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        NSSound(named: "Basso")?.play()
        errorItem.title = "Error: " + error.localizedDescription.prefix(80)
        errorItem.isHidden = false
        setIcon("exclamationmark.triangle")
    }

    private func setIcon(_ symbol: String, tint: NSColor? = nil) {
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Hevi")
        status.button?.contentTintColor = tint
    }

    // Speech recognition

    private func refreshEngine() {
        let engine = Engine.current
        localItem.state = engine == .local ? .on : .off
        cloudItem.state = engine == .cloud ? .on : .off
        removeItem.isHidden = !LocalModel.isInstalled
    }

    private func chooseEngine() {
        let alert = NSAlert()
        alert.messageText = "How should Hevi turn your voice into text?"
        alert.informativeText = """
        On This Mac: free, works offline, and your voice never leaves your computer. Downloads \(LocalModel.megabytes) MB once. Makes more mistakes, above all with English words inside Vietnamese.

        Cloud: the most accurate. Needs your own OpenAI or ElevenLabs API key, about $3 a month for 30 minutes a day.

        You can change this at any time from the microphone in the menu bar.
        """
        for title in ["On This Mac", "Cloud", "Later"] { alert.addButton(withTitle: title) }
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: useLocal()
        case .alertSecondButtonReturn: useCloud()
        default: break
        }
    }

    /// The engine changes only once the model is there, so a cancelled download leaves everything as it was.
    @objc private func useLocal() {
        Task {
            do {
                if !LocalModel.isInstalled {
                    guard try await modelWindow.run() else { return }
                    NSSound(named: "Glass")?.play()
                }
                Engine.current = .local
                errorItem.isHidden = true
            } catch { fail(error) }
            refreshEngine()
        }
    }

    @objc private func useCloud() {
        if Keychain.get() == nil { return askKey() }
        Engine.current = .cloud
        refreshEngine()
    }

    /// Stays on this Mac without a model: the next recording offers the download again.
    @objc private func removeModel() {
        Task {
            await LocalTranscriber.shared.unload()
            do { try LocalModel.remove() } catch { fail(error) }
            refreshEngine()
        }
    }

    // Windows

    @objc private func askKey() {
        let alert = NSAlert()
        alert.messageText = "OpenAI or ElevenLabs API key"
        alert.informativeText = "Paste a key from OpenAI (platform.openai.com/api-keys) or ElevenLabs (elevenlabs.io → Developers → API Keys). Hevi sees which one it is."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Keychain.set(key)
        Engine.current = .cloud
        refreshEngine()
    }

    /// Without the build number, which macOS adds in parentheses. The copyright moves to the credits,
    /// the only text that can hold a link: its second line is the website.
    @objc private func showAbout() {
        let notice = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? ""
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSMutableAttributedString(string: notice, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        if let line = notice.firstIndex(of: "\n") {
            let site = notice[notice.index(after: line)...]
            credits.addAttribute(.link, value: "https://\(site)", range: NSRange(site.startIndex..., in: notice))
        }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.version: "", .credits: credits, .init(rawValue: "Copyright"): ""])
    }

    /// Never visible, but without it ⌘V doesn't work in the API key field.
    private func editMenu() -> NSMenu {
        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: "Edit")
        for (title, action, key) in [
            ("Cut", #selector(NSText.cut), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste), "v"), ("Select All", #selector(NSText.selectAll), "a"),
        ] { edit.submenu!.addItem(withTitle: title, action: action, keyEquivalent: key) }
        let menu = NSMenu()
        menu.addItem(NSMenuItem())  // the first menu always belongs to the app
        menu.addItem(edit)
        return menu
    }

    // Updates

    private func refreshUpdate() {
        updateItem.isHidden = updater.failed == nil
        updateItem.title = isUpdating ? "Updating…" : "Update to \(updater.failed ?? "")"
        updateItem.action = isUpdating ? nil : #selector(update)
    }

    @objc private func update() {
        isUpdating = true
        refreshUpdate()
        Task {
            do {
                try await updater.relaunch()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t update Hevi"
                alert.informativeText = "\(error.localizedDescription)\n\nYou can download the new version and replace the app yourself."
                alert.addButton(withTitle: "Open Download Page")
                alert.addButton(withTitle: "Cancel")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(Updater.page) }
            }
            isUpdating = false
            refreshUpdate()
        }
    }
}
