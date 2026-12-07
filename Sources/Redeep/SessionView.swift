import SwiftUI
import AppKit
import RedeepCore

/// The session window: the RDP framebuffer plus a small toolbar.
struct SessionView: View {
    @Environment(\.dismissWindow) private var dismissWindow

    let request: SessionRequest?

    var body: some View {
        if let request = request {
            SessionContent(request: request, dismissWindow: dismissWindow)
        } else {
            Text("No session")
        }
    }
}

/// The actual session window content (owns the view model and the RDP view).
private struct SessionContent: View {
    let request: SessionRequest
    let dismissWindow: DismissWindowAction

    @StateObject private var viewModel: SessionViewModel
    @State private var rdpView: RDPView?

    init(request: SessionRequest, dismissWindow: DismissWindowAction) {
        self.request = request
        self.dismissWindow = dismissWindow
        _viewModel = StateObject(wrappedValue: SessionViewModel(connection: request.connection))
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar

            Divider()

            ZStack {
                if let rdpView {
                    // The RDPView owns the framebuffer rendering.
                    FlippedRDPView(rdpView: rdpView)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if !viewModel.isConnected {
                    overlay
                }
            }
            .background(Color.black)
        }
        .frame(width: CGFloat(request.connection.desktopWidth), height: CGFloat(request.connection.desktopHeight))
        .onAppear {
            viewModel.connect()
            setupView()
            // The view can appear already-connected: phase and isConnected are
            // set in the same synchronous block, so .onChange may not fire.
            // Wire the view up here — .onChange only covers later transitions.
            if viewModel.isConnected, let rdpView {
                rdpView.sessionDidConnect()
                DispatchQueue.main.async { self.makeFirstResponder(rdpView) }
            }
        }
        .onDisappear {
            viewModel.destroy()
            rdpView = nil
        }
        .onChange(of: viewModel.isConnected) { _, connected in
            guard let rdpView else { return }
            if connected {
                rdpView.sessionDidConnect()
                DispatchQueue.main.async { self.makeFirstResponder(rdpView) }
            } else {
                rdpView.sessionDidDisconnect()
            }
        }
        .onChange(of: viewModel.phase) { _, phase in
            // User-initiated disconnect: close the window.
            if phase == .disconnected {
                dismissWindow()
            }
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack {
            Label("Redeep", systemImage: "desktopcomputer")
                .font(.headline)

            Spacer()

            Text(request.connection.displayName)
                .foregroundStyle(.secondary)
                .font(.system(size: 13, design: .monospaced))

            Spacer()

            Button(viewModel.phase == .failed ? "Close" : "Disconnect") {
                if viewModel.phase == .failed {
                    dismissWindow()
                } else {
                    viewModel.disconnect()
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Overlay

    private var overlay: some View {
        VStack(spacing: 16) {
            if viewModel.phase == .failed {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 44))
                    .foregroundStyle(.red)

                Text(viewModel.errorMessage ?? "Connection failed.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            } else {
                ProgressView()
                    .controlSize(.large)
                Text("Connecting…")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Setup

    private func setupView() {
        guard let session = viewModel.session else { return }
        let view = RDPView(session: session)
        rdpView = view

        // Wire session callbacks into the view. The view model owns
        // onStateChange (it drives the phase/spinner); the view only handles
        // rendering + input side effects.
        session.onFrameUpdated = { [weak view] _ in
            view?.needsDisplay = true
        }
        session.onDesktopResized = { [weak view] width, height in
            view?.sessionDidResizeDesktop(width: width, height: height)
        }
        session.onRemoteCursorSet = { [weak view] data, w, h, sx, sy in
            view?.sessionDidSetRemoteCursor(data: data, width: w, height: h, hotspotX: sx, hotspotY: sy)
        }
        session.onRemoteCursorNull = { [weak view] in
            view?.sessionDidSetRemoteCursorNull()
        }
        session.onRemoteCursorDefault = { [weak view] in
            view?.sessionDidSetRemoteCursorDefault()
        }
        session.onRemoteCursorPosition = { _, _ in }
    }

    private func makeFirstResponder(_ view: RDPView) {
        view.window?.makeFirstResponder(view)
    }
}

/// Wraps the NSView in a SwiftUI view.
private struct FlippedRDPView: NSViewRepresentable {
    let rdpView: RDPView

    func makeNSView(context: Context) -> RDPView {
        rdpView
    }

    func updateNSView(_ nsView: RDPView, context: Context) {}
}
