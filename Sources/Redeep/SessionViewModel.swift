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

    /// The underlying session, created by `connect()`. The view reads it to
    /// create the `RDPView` and wire rendering callbacks.
    private(set) var session: RDPSession?

    /// Set when the user cancelled the connection — suppresses the
    /// "Connection failed" message for the resulting .failed state.
    private var userRequestedStop = false

    init(connection: SavedConnection) {
        self.connection = connection
    }

    /// Begin a connection attempt.
    func connect() {
        guard phase == .idle else { return }

        errorMessage = nil
        userRequestedStop = false
        phase = .connecting
        isConnected = false

        let session = RDPSession()
        self.session = session

        session.onStateChange = { [weak self] state in
            self?.handleStateChange(state)
        }
        session.onLogOnError = { [weak self] data, type in
            self?.errorMessage = "Logon failed (error \(data), type \(type))."
        }

        session.start(config: connection.config)
    }

    /// Request a disconnect (user-initiated).
    func disconnect() {
        userRequestedStop = true
        session?.stop()
    }

    /// Tear down the session. Safe to call from any thread.
    func destroy() {
        session?.destroy()
        session = nil
    }

    private func handleStateChange(_ state: RDPConnectionState) {
        switch state {
        case .connecting, .authenticating:
            phase = .connecting
            isConnected = false
        case .connected:
            phase = .connected
            isConnected = true
        case .disconnected:
            // User-initiated disconnect — the view closes the window.
            isConnected = false
            phase = .disconnected
        case .failed:
            // A user-initiated cancel is not a failure — go back silently.
            if userRequestedStop {
                userRequestedStop = false
                errorMessage = nil
                phase = .disconnected
            } else {
                errorMessage = errorMessage ?? "Connection failed. Check the hostname and credentials."
                phase = .failed
            }
            isConnected = false
        }
    }
}
