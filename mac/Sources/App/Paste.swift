import AppKit

/// Pastes through the clipboard, then puts the user's clipboard back, unless something else changed it meanwhile.
func paste(_ text: String) {
    let clipboard = NSPasteboard.general
    let saved = (clipboard.pasteboardItems ?? []).map { item -> NSPasteboardItem in
        let copy = NSPasteboardItem()
        for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
        return copy
    }
    clipboard.clearContents()
    clipboard.setString(text, forType: .string)
    let ours = clipboard.changeCount
    let source = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)  // 9 = V
        event?.flags = .maskCommand
        event?.post(tap: .cghidEventTap)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        guard clipboard.changeCount == ours else { return }
        clipboard.clearContents()
        if !saved.isEmpty { clipboard.writeObjects(saved) }
    }
}
