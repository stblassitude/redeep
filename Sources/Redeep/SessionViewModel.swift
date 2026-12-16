import Foundation
import SwiftUI
import RedeepCore

/// Drives the lifecycle of one RDP session in one session window.
@MainActor
final class SessionViewModel: ObservableObject {
    enum Phase {
        case idle
        case connecting
        case connected
        case disconnected
        case failed
    }

    let connection: SavedConnection

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isConnected = false
    @Published var errorMessage: String?
    /// FreeRDP's name for the error (e.g. ERRCONNECT_CONNECT_FAILED), shown
    /// small under the message for troubleshooting.
    @Published private(set) var errorDetail: String?
    /// What the connection attempt is doing right now, for the status panel.
    @Published private(set) var statusText = String(localized: "Connecting…")
    /// Whether the host supports dynamic framebuffer resizing (resizable mode).
    @Published private(set) var resizeSupported = false
    /// The desktop size the host actually uses. Starts as the requested size
    /// and follows the host: it can force a different size at connect time
    /// or resize the desktop later (on its own or in answer to a request).
    @Published private(set) var desktopSize: CGSize
    /// A server certificate waiting for the user's decision; the connection
    /// is paused until `answerCertificate(_:)` is called.
    @Published private(set) var pendingCertificate: RDPCertificateInfo?
    /// Whether the window can show the session: the host is connected, has
    /// drawn, and has settled on its desktop size. Until then the window keeps
    /// the status panel, so it is never shown at a size the host then changes
    /// (a host may accept the requested size and switch to its own right after).
    @Published private(set) var sessionReady = false
    private var frameSeen = false
    private var settleTask: Task<Void, Never>?
    private var readyDeadlineTask: Task<Void, Never>?
    /// How long the size must stay unchanged after the first frame.
    private static let settleDelay: Duration = .milliseconds(300)
    /// Show the session after this long even if the host has not drawn.
    private static let readyDeadline: Duration = .seconds(5)
    private var certificateReply: (@Sendable (RDPCertificateDecision) -> Void)?

    /// The underlying session, created by `connect()`. The view reads it to
    /// create the `RDPView` and wire rendering callbacks.
    private(set) var session: RDPSession?

    /// The pasteboard ↔ session bridge, created by `connect()`.
    private var clipboardBridge: ClipboardBridge?

    init(connection: SavedConnection) {
        self.connection = connection
        self.desktopSize = CGSize(width: connection.desktopWidth, height: connection.desktopHeight)
    }

    /// Record the desktop size the host reported.
    func updateDesktopSize(width: UInt32, height: UInt32) {
        guard width > 0, height > 0 else { return }
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        if size != desktopSize {
            desktopSize = size
            // Still settling: wait for the size to stay put again.
            if frameSeen, phase == .connected, !sessionReady {
                scheduleSettle()
            }
        }
    }

    /// The host drew a frame.
    func frameUpdated() {
        guard !frameSeen else { return }
        frameSeen = true
        if phase == .connected, !sessionReady {
            scheduleSettle()
        }
    }

    private func scheduleSettle() {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.markSessionReady()
        }
    }

    private func markSessionReady() {
        guard phase == .connected, !sessionReady else { return }
        settleTask?.cancel()
        readyDeadlineTask?.cancel()
        sessionLog.notice("showing the session at \(Int(self.desktopSize.width))×\(Int(self.desktopSize.height))")
        sessionReady = true
    }

    /// Begin a connection attempt.
    func connect() {
        guard phase == .idle else { return }

        errorMessage = nil
        errorDetail = nil
        statusText = String(localized: "Connecting to \(connection.hostname)…")
        phase = .connecting
        isConnected = false

        let session = RDPSession()
        self.session = session

        session.onStateChange = { [weak self] state in
            self?.handleStateChange(state)
        }
        session.onConnectError = { [weak self] error in
            guard let self, !error.isCancelled else { return }
            self.errorMessage = error.message(
                hostname: self.connection.hostname,
                port: UInt16(clamping: self.connection.port)
            )
            self.errorDetail = error.name
        }
        session.onLogOnError = { [weak self] data, type in
            self?.errorMessage = String(localized: "Logon failed (error \(data), type \(type)).")
        }
        session.onResizeSupported = { [weak self] supported in
            self?.resizeSupported = supported
        }
        session.onCertificateVerify = { [weak self] info, reply in
            guard let self else {
                reply(.reject)
                return
            }
            // Only one prompt at a time: a previous one still open is rejected.
            self.certificateReply?(.reject)
            self.certificateReply = reply
            self.pendingCertificate = info
            self.statusText = String(localized: "Verifying certificate…")
        }

        // Clipboard redirection: the bridge observes the pasteboard and pushes
        // the text to the session, and writes server-sent text to the pasteboard.
        let bridge = ClipboardBridge(session: session)
        clipboardBridge = bridge
        session.onClipboardReceived = { [weak bridge] formatId, data in
            bridge?.handleServerText(formatId: formatId, data: data)
        }
        session.onClipboardCleared = { [weak bridge] in
            bridge?.handleServerCleared()
        }
        bridge.start()

        let password = PasswordStore.password(for: connection.id) ?? ""
        session.start(config: connection.config(password: password))
    }

    /// Answer the pending certificate prompt and let the connection continue.
    func answerCertificate(_ decision: RDPCertificateDecision) {
        let reply = certificateReply
        certificateReply = nil
        pendingCertificate = nil
        statusText = String(localized: "Connecting to \(connection.hostname)…")
        reply?(decision)
    }

    /// Tear down the session. Safe to call from any thread.
    func destroy() {
        settleTask?.cancel()
        readyDeadlineTask?.cancel()
        // Stopping the session also releases a pending certificate prompt.
        certificateReply = nil
        pendingCertificate = nil
        // Remove the pasteboard subscription before tearing down the session so
        // no more setClipboardText calls race the worker thread's cleanup.
        clipboardBridge?.stop()
        clipboardBridge = nil
        session?.destroy()
        session = nil
    }

    private func handleStateChange(_ state: RDPConnectionState) {
        switch state {
        case .connecting, .authenticating:
            statusText = state == .authenticating
                ? String(localized: "Authenticating…")
                : String(localized: "Connecting to \(connection.hostname)…")
            phase = .connecting
            isConnected = false
        case .connected:
            // The host may have picked a different size than the one requested
            // (no desktop-resize event is sent for that): read the actual size.
            if let size = session?.desktopSize() {
                sessionLog.notice("connected: requested \(self.connection.desktopWidth)×\(self.connection.desktopHeight), host uses \(size.width)×\(size.height)")
                updateDesktopSize(width: size.width, height: size.height)
            }
            phase = .connected
            isConnected = true
            statusText = String(localized: "Starting the session…")
            if frameSeen {
                scheduleSettle()
            }
            readyDeadlineTask = Task { [weak self] in
                try? await Task.sleep(for: Self.readyDeadline)
                guard !Task.isCancelled else { return }
                self?.markSessionReady()
            }
        case .disconnected:
            // User-initiated disconnect — the view closes the window.
            isConnected = false
            phase = .disconnected
        case .failed:
            pendingCertificate = nil
            certificateReply = nil
            errorMessage = errorMessage ?? String(localized: "Connection failed. Check the hostname and credentials.")
            phase = .failed
            isConnected = false
        }
    }
}
