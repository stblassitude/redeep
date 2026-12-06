import SwiftUI
import AppKit
import RedeepCore

/// The session view: the RDP framebuffer plus a small toolbar.
struct SessionView: View {
    let session: RDPSession?
    @ObservedObject var viewModel: ContentViewModel

    @State private var rdpView: RDPView?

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
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                        Text(viewModel.sessionState == .failed ? "Connection failed" : "Connecting…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .background(Color.black)
        }
        .onAppear {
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
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack {
            Label("Redeep", systemImage: "desktopcomputer")
                .font(.headline)

            Spacer()

            Text(viewModel.config.hostname)
                .foregroundStyle(.secondary)
                .font(.system(size: 13, design: .monospaced))

            Spacer()

            Button("Disconnect") {
                viewModel.disconnect()
            }
            .buttonStyle(.bordered)

            Button("Back") {
                viewModel.backToForm()
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Setup

    private func setupView() {
        guard let session else { return }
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
