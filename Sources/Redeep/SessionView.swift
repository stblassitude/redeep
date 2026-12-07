import SwiftUI
import AppKit
import RedeepCore

/// The session window: the RDP framebuffer, sized to the desktop.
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
        .frame(minWidth: 320, minHeight: 320 * desktopSize.height / desktopSize.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowConfigurator(
            title: request.connection.displayName,
            desktopSize: desktopSize
        ))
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
            // The session ended on its own (e.g. the server dropped): close the window.
            if phase == .disconnected {
                dismissWindow()
            }
        }
    }

    /// The desktop size (in points) — the fixed resolution the framebuffer renders at.
    private var desktopSize: CGSize {
        CGSize(
            width: CGFloat(request.connection.desktopWidth),
            height: CGFloat(request.connection.desktopHeight)
        )
    }

    /// The initial content size: the desktop at 1:1, scaled down to fit the
    /// screen the window will appear on.
    private var fitSize: CGSize {
        WindowConfigurator.initialContentSize(desktopSize)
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
        // The overlay fills the content area so SwiftUI sizes the window for
        // the fit size before the RDPView is inserted.
        .frame(width: fitSize.width, height: fitSize.height)
    }

    // MARK: - Setup

    private func setupView() {
        guard let session = viewModel.session else { return }
        let view = RDPView(session: session)
        // Give the view the fit size so SwiftUI opens the window at that size.
        view.intrinsicSize = fitSize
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

/// Applies the session window's title, aspect ratio and initial size.
///
/// The hosting window is not attached to the view yet when `makeNSView` runs,
/// so these are applied once the view is in the hierarchy (the same deferred-
/// dispatch pattern as `makeFirstResponder`). The initial size is applied
/// once — the window stays user-resizable afterwards.
private struct WindowConfigurator: NSViewRepresentable {
    let title: String
    let desktopSize: CGSize

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let title = self.title
        let desktopSize = self.desktopSize
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window, !coordinator.didConfigure else { return }
            coordinator.didConfigure = true
            window.title = title
            // The RDP resolution is fixed — keep the window's aspect ratio at
            // the desktop's ratio while resizing.
            window.contentAspectRatio = Self.reducedAspectRatio(desktopSize)
            // Open at 1:1 (desktop size), scaled down to fit the screen it will
            // appear on. Applied once, after the window exists — this overrides
            // the stale window frame SwiftUI restores from the plist.
            window.setContentSize(Self.initialContentSize(desktopSize))
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.title = title
    }

    final class Coordinator {
        var didConfigure = false
    }

    /// The desktop size reduced to its simplest whole-number ratio, e.g.
    /// 1280×800 → 8×5. Keeping the ratio reduced (rather than the exact pixel
    /// size) lets the window resize to any scale, not just at the desktop's
    /// exact dimensions.
    static func reducedAspectRatio(_ desktop: CGSize) -> NSSize {
        let w = Int(desktop.width)
        let h = Int(desktop.height)
        guard w > 0, h > 0 else { return .zero }
        let g = gcd(w, h)
        return NSSize(width: w / g, height: h / g)
    }

    /// The initial content size: the desktop at 1:1, or scaled down to fit
    /// the visible frame of the screen the window will appear on.
    static func initialContentSize(_ desktop: CGSize) -> CGSize {
        guard let screen = screenUnderMouse() ?? NSScreen.main else { return desktop }
        // Chrome allowance: title bar, borders and a small safety margin.
        let chrome = NSSize(width: 24, height: 48)
        let available = NSSize(
            width: max(screen.visibleFrame.width - chrome.width, 1),
            height: max(screen.visibleFrame.height - chrome.height, 1)
        )
        let scale = min(1.0, available.width / desktop.width, available.height / desktop.height)
        return NSSize(width: desktop.width * scale, height: desktop.height * scale)
    }

    /// The screen the new window will appear on (the one under the cursor,
    /// which is where macOS places new windows).
    static func screenUnderMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) }
    }

    static func gcd(_ a: Int, _ b: Int) -> Int {
        b == 0 ? a : gcd(b, a % b)
    }
}
