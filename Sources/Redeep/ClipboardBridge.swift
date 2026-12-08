import AppKit
import RedeepCore

/// Bridges the local pasteboard and the RDP session's clipboard redirection.
///
/// - Local → remote: polls `NSPasteboard.general` for changes and pushes the
///   text to the session (the shim advertises it to the host).
/// - Remote → local: writes server-sent text to the pasteboard.
///
/// The pasteboard is global; text we write to it from the server is recorded
/// (`lastServerText`) so the echo back into the session is skipped.
@MainActor
final class ClipboardBridge {
    private weak var session: RDPSession?
    private var timer: Timer?
    private var lastChangeCount = -1
    private var lastServerText: String?

    /// RDP clipboard format ids (see winpr/user.h).
    private enum FormatId {
        static let text: UInt32 = 1    // CF_TEXT
        static let oemText: UInt32 = 7 // CF_OEMTEXT
        static let unicodeText: UInt32 = 13 // CF_UNICODETEXT
    }

    init(session: RDPSession) {
        self.session = session
    }

    /// Subscribe to the pasteboard and advertise the current text.
    func start() {
        lastChangeCount = NSPasteboard.general.changeCount
        pushCurrentPasteboardText()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkPasteboard()
            }
        }
    }

    /// Remove the timer. The pasteboard itself is left untouched.
    func stop() {
        timer?.invalidate()
        timer = nil
        lastServerText = nil
    }

    // MARK: - Remote → local

    /// Write server-sent text to the pasteboard.
    func handleServerText(formatId: UInt32, data: Data) {
        guard let text = decode(formatId: formatId, data: data) else { return }
        if text.isEmpty {
            handleServerCleared()
            return
        }
        lastServerText = text
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Clear the pasteboard (the server cleared its clipboard).
    func handleServerCleared() {
        lastServerText = nil
        NSPasteboard.general.clearContents()
    }

    // MARK: - Local → remote

    /// Poll the pasteboard and push the text if it changed.
    private func checkPasteboard() {
        let count = NSPasteboard.general.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        pushCurrentPasteboardText()
    }

    /// Push the current pasteboard text to the session (or clear it).
    private func pushCurrentPasteboardText() {
        let text = NSPasteboard.general.string(forType: .string)
        // Skip the echo of text we just wrote from the server.
        guard text != lastServerText else { return }
        guard let text, !text.isEmpty else {
            session?.clearClipboard()
            return
        }
        session?.setClipboardText(text)
    }

    /// Decode the server's data into a string.
    ///
    /// - CF_UNICODETEXT: UTF-16LE (null-terminated).
    /// - CF_TEXT / CF_OEMTEXT: ANSI (Windows-1252, null-terminated).
    private func decode(formatId: UInt32, data: Data) -> String? {
        let encoding: String.Encoding
        switch formatId {
        case FormatId.unicodeText:
            encoding = .utf16LittleEndian
        case FormatId.text, FormatId.oemText:
            encoding = .windowsCP1252
        default:
            return nil
        }
        guard var text = String(data: data, encoding: encoding) else { return nil }
        // Strip the trailing NUL terminator (standard convention).
        if text.hasSuffix("\u{0}") { text.removeLast() }
        return text
    }
}
