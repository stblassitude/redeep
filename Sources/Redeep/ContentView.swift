import SwiftUI
import RedeepCore

/// Top-level view: shows the connection form, then hands off to the session.
struct ContentView: View {
    // @StateObject (not @State) — the phase-based switch must re-render when
    // the view model publishes changes. Plain @State would never subscribe to
    // objectWillChange, so the phase transition (form -> session view) would
    // be invisible and clicking Connect would appear to do nothing.
    @StateObject private var viewModel = ContentViewModel()

    var body: some View {
        Group {
            switch viewModel.phase {
            case .idle, .connecting:
                ConnectionView(viewModel: viewModel)
            case .connected, .disconnected:
                SessionView(session: viewModel.session, viewModel: viewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            // The window exists now — make sure it's the key window so
            // key events reach the form instead of the Terminal.
            activateApp()
        }
    }
}

/// Drives the transition between the connection form and the session view.
@MainActor
final class ContentViewModel: ObservableObject {
    enum Phase {
        case idle
        case connecting
        case connected
        case disconnected
    }

    @Published private(set) var phase: Phase = .idle
    @Published var config = RDPConnectionConfig(hostname: "")
    @Published var errorMessage: String?
    @Published var isConnected = false
    @Published var sessionState: RDPConnectionState = .disconnected

    private(set) var session: RDPSession?

    /// Set when the user cancelled the connection — suppresses the
    /// "Connection failed" message for the resulting .failed state.
    private var userRequestedStop = false

    /// Begin a connection attempt.
    func connect() {
        // Guard against duplicate connections: a click while one is in flight
        // would leak the old session's worker thread and re-wire callbacks.
        guard phase != .connecting else { return }

        guard !config.hostname.isEmpty else {
            errorMessage = "Please enter a hostname."
            return
        }

        errorMessage = nil
        userRequestedStop = false
        phase = .connecting
        isConnected = false

        let session = RDPSession()
        self.session = session

        session.onStateChange = { [weak self] state in
            self?.handleStateChange(state)
        }
        session.onDesktopResized = { [weak self] width, height in
            self?.handleDesktopResized(width: width, height: height)
        }
        session.onLogOnError = { [weak self] data, type in
            self?.errorMessage = "Logon failed (error \(data), type \(type))."
        }

        session.start(config: config)
    }

    /// Request a disconnect (user-initiated).
    func disconnect() {
        userRequestedStop = true
        session?.stop()
    }

    /// Back to the connection form.
    func backToForm() {
        session?.destroy()
        session = nil
        phase = .idle
        isConnected = false
        sessionState = .disconnected
    }

    private func handleStateChange(_ state: RDPConnectionState) {
        sessionState = state
        switch state {
        case .connecting, .authenticating:
            phase = .connecting
            isConnected = false
        case .connected:
            phase = .connected
            isConnected = true
        case .disconnected:
            // Briefly show the final frame, then tear down and return to the form.
            isConnected = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.backToForm()
            }
        case .failed:
            // A user-initiated cancel is not a failure — go back to the form silently.
            if userRequestedStop {
                userRequestedStop = false
                errorMessage = nil
            } else {
                errorMessage = "Connection failed. Check the hostname and credentials."
            }
            isConnected = false
            phase = .idle
            // Destroy the session to avoid orphan threads.
            session?.destroy()
            session = nil
        }
    }

    private func handleDesktopResized(width: UInt32, height: UInt32) {
        // The RDPView observes this via the session directly.
    }
}
