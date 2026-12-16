import SwiftUI
import AppKit
import RedeepCore

/// The session window. While the connection is being set up it is a small
/// status panel (progress, errors, Cancel); once the host is connected and the
/// desktop size is known, it turns into the session window showing the RDP
/// framebuffer, sized to the desktop.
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

    @EnvironmentObject private var scaleController: SessionScaleController
    @StateObject private var viewModel: SessionViewModel
    @State private var rdpView: RDPView?
    /// Set once the host has connected: from then on the window shows the
    /// session (also when the connection is lost later), never the panel again.
    @State private var sessionShown = false

    init(request: SessionRequest, dismissWindow: DismissWindowAction) {
        self.request = request
        self.dismissWindow = dismissWindow
        _viewModel = StateObject(wrappedValue: SessionViewModel(connection: request.connection))
    }

    var body: some View {
        Group {
            if sessionShown {
                sessionBody
            } else {
                statusPanel
            }
        }
        .background(WindowConfigurator(
            title: request.connection.displayName,
            desktopSize: desktopSize,
            sessionShown: sessionShown,
            isResizable: isResizable,
            sessionProvider: { [viewModel] in viewModel.session },
            scaleController: scaleController
        ))
        .onAppear {
            viewModel.connect()
            setupView()
            // The view can appear already-connected: phase and isConnected are
            // set in the same synchronous block, so .onChange may not fire.
            // Wire the view up here — .onChange only covers later transitions.
            if viewModel.isConnected, let rdpView {
                rdpView.sessionDidConnect()
                if viewModel.sessionReady {
                    showSession(rdpView)
                }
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
            } else {
                rdpView.sessionDidDisconnect()
            }
        }
        .onChange(of: viewModel.sessionReady) { _, ready in
            // Connected, drawn, and the size has settled: show the session.
            if ready, let rdpView {
                showSession(rdpView)
            }
        }
        .onChange(of: viewModel.phase) { _, phase in
            // The session ended on its own (e.g. the server dropped): close the window.
            if phase == .disconnected {
                dismissWindow()
            }
        }
    }

    /// The desktop size (in points): the requested size until the host reports
    /// the size it actually uses, which can differ — the host may force a
    /// different size at connect time, or resize the desktop later. In scaling
    /// mode the framebuffer is drawn at this size, scaled to the window; in
    /// resizable mode the framebuffer follows the window.
    private var desktopSize: CGSize {
        viewModel.desktopSize
    }

    /// Whether the host supports dynamic framebuffer resizing — when true the
    /// window is in resizable mode (the framebuffer follows the window),
    /// otherwise it is in scaling mode (the framebuffer scales to the window).
    private var isResizable: () -> Bool {
        { [viewModel] in viewModel.resizeSupported }
    }

    private var isFailed: Bool { viewModel.phase == .failed }

    // MARK: - Status panel

    /// Shown while the connection is set up: what is happening, the error if
    /// it failed, and a button that cancels the attempt or closes the window.
    /// Fixed size — the scene's `.contentSize` resizability keeps the window
    /// from being resized while it shows the panel.
    @ViewBuilder
    private var statusPanel: some View {
        if let certificate = viewModel.pendingCertificate {
            CertificatePromptView(
                certificate: certificate,
                onTrustAlways: { viewModel.answerCertificate(.trustAlways) },
                onTrustOnce: { viewModel.answerCertificate(.trustOnce) },
                onCancel: {
                    viewModel.answerCertificate(.reject)
                    dismissWindow()
                }
            )
            .padding(20)
            .frame(width: 520)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            progressPanel
        }
    }

    /// Progress, or the error once the attempt failed.
    private var progressPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if isFailed {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(.orange)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 4) {
                    Text(isFailed ? String(localized: "Connection failed") : viewModel.statusText)
                        .font(.headline)
                    Text(verbatim: "\(request.connection.hostname):\(request.connection.port)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if isFailed {
                VStack(alignment: .leading, spacing: 6) {
                    Text(viewModel.errorMessage ?? String(localized: "Connection failed."))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = viewModel.errorDetail {
                        Text(verbatim: detail)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            HStack {
                Spacer()
                if isFailed {
                    Button("Close") { dismissWindow() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismissWindow() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Session

    /// The framebuffer, plus the error when the connection is lost later.
    private var sessionBody: some View {
        ZStack {
            if let rdpView {
                // The RDPView owns the framebuffer rendering.
                FlippedRDPView(rdpView: rdpView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if isFailed {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 44))
                        .foregroundStyle(.red)

                    Text(viewModel.errorMessage ?? String(localized: "Connection failed."))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }
        }
        .background(Color.black)
        .frame(minWidth: 320, minHeight: 320 * desktopSize.height / desktopSize.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Setup

    private func setupView() {
        guard let session = viewModel.session else { return }
        let view = RDPView(session: session)
        rdpView = view

        // Wire session callbacks into the view. The view model owns
        // onStateChange (it drives the phase/spinner); the view only handles
        // rendering + input side effects.
        session.onFrameUpdated = { [weak view, weak viewModel] _ in
            view?.needsDisplay = true
            viewModel?.frameUpdated()
        }
        session.onDesktopResized = { [weak view, weak viewModel] width, height in
            view?.sessionDidResizeDesktop(width: width, height: height)
            // The window follows the size the host actually uses.
            viewModel?.updateDesktopSize(width: width, height: height)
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

    /// Replace the status panel with the session, sized to the settled desktop.
    private func showSession(_ rdpView: RDPView) {
        sessionShown = true
        DispatchQueue.main.async { self.makeFirstResponder(rdpView) }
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

/// Applies the session window's title, aspect ratio and size.
///
/// The hosting window is not attached to the view yet when `makeNSView` runs,
/// so these are applied once the view is in the hierarchy (the same deferred-
/// dispatch pattern as `makeFirstResponder`). While the window shows the
/// status panel, SwiftUI sizes it to the panel. When the session is shown,
/// the window is sized once to the desktop the host uses, and stays
/// user-resizable afterwards.
///
/// The sizing works in terms of the CONTENT area, never the outside frame:
/// the scaled framebuffer size (the content area) is constrained to the
/// desktop's aspect ratio, and the window chrome is added to it to get the
/// outside size — see `applySessionSize`.
private struct WindowConfigurator: NSViewRepresentable {
    let title: String
    let desktopSize: CGSize
    /// Whether the window shows the session (rather than the status panel).
    let sessionShown: Bool
    /// Whether the host supports dynamic framebuffer resizing (resizable mode).
    let isResizable: () -> Bool
    /// Supplies the current session (may be nil before it is created).
    let sessionProvider: () -> RDPSession?
    /// App-level controller that tracks this window for the Window menu.
    let scaleController: SessionScaleController

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let title = self.title
        let coordinator = context.coordinator
        coordinator.sessionProvider = sessionProvider
        coordinator.isResizable = isResizable
        DispatchQueue.main.async {
            guard let window = view.window, !coordinator.didConfigure else { return }
            coordinator.didConfigure = true
            coordinator.window = window
            window.title = title
            // The status panel opens centered on the screen (SwiftUI may
            // otherwise place it where a previous window was).
            window.center()
            // Forward window resizes to the host in resizable mode.
            coordinator.observeWindowResize(window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Re-apply on every layout pass so the title, the content-size aspect
        // ratio and the scale target's resize flag survive SwiftUI's re-layouts.
        guard let window = nsView.window else { return }
        window.title = title
        let coordinator = context.coordinator
        guard sessionShown else {
            // The status panel: free of any aspect ratio, sized by SwiftUI.
            window.contentAspectRatio = .zero
            return
        }
        Self.applyAspectRatio(window: window, desktopSize: desktopSize, resizable: isResizable())

        // First pass showing the session: size the window to the desktop the
        // host uses (known now, the host has connected) and hook it up to the
        // window-scaling commands.
        guard coordinator.sessionSized else {
            coordinator.sessionSized = true
            coordinator.desktopSize = desktopSize
            let target = SessionScaleTarget(window: window, desktopSize: desktopSize)
            target.resizeSupported = isResizable()
            scaleController.register(window: window, target: target)
            coordinator.scaleTarget = target
            let desktopSize = self.desktopSize
            DispatchQueue.main.async {
                Self.applySessionSize(window: window, desktopSize: desktopSize)
            }
            return
        }

        coordinator.scaleTarget?.resizeSupported = isResizable()
        coordinator.scaleTarget?.desktopSize = desktopSize
        // The host uses a different desktop size than the window was sized
        // for (it resized the desktop later): resize the window to match.
        if desktopSize != coordinator.desktopSize {
            let oldSize = coordinator.desktopSize
            coordinator.desktopSize = desktopSize
            let resizable = isResizable()
            DispatchQueue.main.async {
                Self.applyDesktopSize(window: window, from: oldSize, to: desktopSize, resizable: resizable)
            }
        }
    }

    @MainActor
    final class Coordinator {
        var didConfigure = false
        /// Whether the window has been sized for the session yet.
        var sessionSized = false
        weak var window: NSWindow?
        weak var scaleTarget: SessionScaleTarget?
        var sessionProvider: () -> RDPSession? = { nil }
        var isResizable: () -> Bool = { false }
        /// The desktop size the window is currently sized for.
        var desktopSize: CGSize = .zero
        private var resizeObserver: NSObjectProtocol?
        private var resizeWork: DispatchWorkItem?

        /// Observe window resizes and forward them to the host (resizable mode),
        /// debounced so a drag produces one request.
        func observeWindowResize(_ window: NSWindow) {
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.scheduleResizeRequest()
                }
            }
        }

        private func scheduleResizeRequest() {
            resizeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.sendResizeRequest() }
            resizeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        private func sendResizeRequest() {
            guard sessionSized, let window = self.window, self.isResizable(), let session = self.sessionProvider() else { return }
            let content = window.contentLayoutRect.size
            let width = UInt32(max(2, Int(content.width.rounded())))
            let height = UInt32(max(2, Int(content.height.rounded())))
            // Already at that size — e.g. the window was just resized to the
            // size the host forced: asking again would only repeat it.
            guard CGFloat(width) != desktopSize.width || CGFloat(height) != desktopSize.height else { return }
            _ = session.resizeTo(width: width, height: height)
        }

        isolated deinit {
            if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
            resizeWork?.cancel()
        }
    }

    /// Keep the CONTENT size at the desktop's aspect ratio in scaling mode —
    /// the framebuffer is drawn scaled to the window, so the content area
    /// keeps the desktop's ratio while the user resizes. In resizable mode the
    /// window is free-form: the framebuffer follows the window's content size.
    static func applyAspectRatio(window: NSWindow, desktopSize: CGSize, resizable: Bool) {
        window.contentAspectRatio = resizable ? .zero : reducedAspectRatio(desktopSize)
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
    /// the visible frame of the screen the window will appear on. The content
    /// area is the scaled framebuffer — the window chrome is added to it to
    /// get the outside size (see `applySessionSize`).
    static func initialContentSize(_ desktop: CGSize, window: NSWindow? = nil) -> CGSize {
        guard let screen = window?.screen ?? screenUnderMouse() ?? NSScreen.main else { return desktop }
        // Subtract the window chrome (title bar + borders) from the space the
        // window can occupy, so the outside size still fits the screen.
        let chrome = window.map(chromeSize) ?? fallbackChrome
        let available = NSSize(
            width: max(screen.visibleFrame.width - chrome.width, 1),
            height: max(screen.visibleFrame.height - chrome.height, 1)
        )
        let scale = min(1.0, available.width / desktop.width, available.height / desktop.height)
        return NSSize(width: desktop.width * scale, height: desktop.height * scale)
    }

    /// The actual window chrome — the difference between the window's outside
    /// frame and its content rectangle (title bar + borders).
    static func chromeSize(_ window: NSWindow) -> NSSize {
        NSSize(
            width: max(window.frame.size.width - window.contentLayoutRect.size.width, 0),
            height: max(window.frame.size.height - window.contentLayoutRect.size.height, 0)
        )
    }

    /// Chrome estimate used before the window exists (the overlay is sized to
    /// match the window it will open at, before the deferred dispatch runs).
    /// A SwiftUI window's title bar is ~32 points.
    static var fallbackChrome: NSSize { NSSize(width: 0, height: 32) }

    /// Turn the status panel into the session window: the content area takes
    /// the desktop size at 1:1, scaled down to fit the screen. The window
    /// grows around the panel's center, kept inside the screen's visible frame.
    static func applySessionSize(window: NSWindow, desktopSize: CGSize) {
        let contentSize = initialContentSize(desktopSize, window: window)
        sessionLog.notice("window sized for desktop \(Int(desktopSize.width))×\(Int(desktopSize.height)): content \(Int(contentSize.width))×\(Int(contentSize.height))")
        let chrome = chromeSize(window)
        let size = CGSize(width: contentSize.width + chrome.width, height: contentSize.height + chrome.height)
        var frame = NSRect(
            x: window.frame.midX - size.width / 2,
            y: window.frame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true)
    }

    /// Resize the window for a new desktop size the host reported.
    ///
    /// Scaling mode: the content area takes the new desktop's aspect ratio at
    /// the current scale. Resizable mode: the content area takes the desktop
    /// size at 100% — the framebuffer matches the content area. Either way
    /// the window is shrunk (keeping the aspect ratio) to fit its screen, and
    /// keeps its center. A fullscreen window is left alone.
    static func applyDesktopSize(window: NSWindow, from oldDesktop: CGSize, to desktop: CGSize, resizable: Bool) {
        guard desktop.width > 0, desktop.height > 0,
              !window.styleMask.contains(.fullScreen) else { return }
        let content = window.contentLayoutRect.size
        var scale: CGFloat = 1
        if !resizable, oldDesktop.width > 0, content.width > 0 {
            scale = content.width / oldDesktop.width
        }
        let chrome = chromeSize(window)
        if let screen = window.screen ?? NSScreen.main {
            let available = NSSize(
                width: max(screen.visibleFrame.width - chrome.width, 1),
                height: max(screen.visibleFrame.height - chrome.height, 1)
            )
            scale = min(scale, available.width / desktop.width, available.height / desktop.height)
        }
        let newContent = CGSize(width: (desktop.width * scale).rounded(), height: (desktop.height * scale).rounded())
        sessionLog.notice("desktop \(Int(oldDesktop.width))×\(Int(oldDesktop.height)) → \(Int(desktop.width))×\(Int(desktop.height)), resizable: \(resizable): content \(Int(content.width))×\(Int(content.height)) → \(Int(newContent.width))×\(Int(newContent.height))")
        guard newContent != content else { return }
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let outside = CGSize(width: newContent.width + chrome.width, height: newContent.height + chrome.height)
        window.setFrame(NSRect(
            x: center.x - outside.width / 2,
            y: center.y - outside.height / 2,
            width: outside.width,
            height: outside.height
        ), display: true)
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
