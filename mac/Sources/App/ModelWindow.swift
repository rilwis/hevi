import AppKit

/// Downloads the local model with a progress bar. Closes itself after a failure; the caller shows the error.
@MainActor
final class ModelWindow {
    private var download: Task<Void, Error>?
    private var window: NSWindow?

    var isDownloading: Bool { download != nil }

    /// Returns false when the user cancelled. A second call while downloading only brings the window back.
    func run() async throws -> Bool {
        if download != nil {
            show()
            return false
        }
        let label = NSTextField(labelWithString: "Downloading speech recognition (\(LocalModel.megabytes) MB)…")
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.maxValue = 1
        bar.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let stack = NSStackView(views: [label, bar, cancel])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 12
        label.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
        // A box around the stack: its own insets are ignored on the side it aligns to.
        let content = NSView()
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        ])
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Hevi"
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.center()
        self.window = window
        show()

        let download = Task { try await LocalModel.install { value in Task { @MainActor in bar.doubleValue = max(bar.doubleValue, value) } } }
        self.download = download
        defer {
            self.download = nil
            window.close()
        }
        do { try await download.value } catch {
            if download.isCancelled { return false }
            throw error
        }
        return true
    }

    private func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func cancel() { download?.cancel() }
}
