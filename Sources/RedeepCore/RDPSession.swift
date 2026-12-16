import Foundation
import CoreGraphics
import CFreeRDP

/// A single RDP session, owning the FreeRDP lifecycle on a background thread.
///
/// Ownership model: the worker thread owns the session lifecycle. It frees the
/// session handle on exit, so the handle can never be freed while the worker is
/// still using it. `destroy()` only signals the worker to stop and waits briefly
/// — it never frees the session itself.
public final class RDPSession: @unchecked Sendable {
    private var handle: OpaquePointer?
    private var callbackBoxUnmanaged: Unmanaged<CallbackBox>?
    private let callbackBox = CallbackBox()
    private let workerFinished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var workerStarted = false
    /// Set by `stop()`: certificate prompts after it are rejected at once.
    private var stopRequested = false
    /// The certificate prompt the session thread is waiting on, if any.
    private var pendingCertificatePrompt: CertificatePrompt?
    /// Certificates the user trusted for this session only ("Trust Once").
    /// FreeRDP may check the certificate again within one connection — it
    /// reconnects when the server drops the handshake while the prompt is open
    /// — and, in FreeRDP 3.34.0–3.34.2, forgets that the certificate was
    /// already accepted. A repeat check of the same certificate is answered
    /// here instead of asking the user again.
    private var trustedOnce: Set<TrustedCertificate> = []

    private struct TrustedCertificate: Hashable {
        let host: String
        let port: UInt16
        let fingerprint: String
    }

    // MARK: - Public callbacks (set by the app)

    /// Connection state transition.
    public var onStateChange: ((RDPConnectionState) -> Void)?
    /// Dirty rect (in desktop coordinates).
    public var onFrameUpdated: ((CGRect) -> Void)?
    /// Desktop resized by the server.
    public var onDesktopResized: ((UInt32, UInt32) -> Void)?
    /// Remote cursor set. RGBA32 bitmap (row 0 = top) + hotspot.
    public var onRemoteCursorSet: ((Data, Int32, Int32, Int32, Int32) -> Void)?
    public var onRemoteCursorNull: (() -> Void)?
    public var onRemoteCursorDefault: (() -> Void)?
    public var onRemoteCursorPosition: ((UInt32, UInt32) -> Void)?
    /// The connection attempt failed — why. Delivered before the `.failed`
    /// state change.
    public var onConnectError: ((RDPConnectError) -> Void)?
    /// Logon error (data = code, type = error type).
    public var onLogOnError: ((UInt32, UInt32) -> Void)?
    /// The host's framebuffer-resize support changed (true = supports resize).
    public var onResizeSupported: ((Bool) -> Void)?
    /// The server sent text data. The format id is the RDP format id
    /// (e.g. 13 = CF_UNICODETEXT); data is raw format data in that format.
    public var onClipboardReceived: ((UInt32, Data) -> Void)?
    /// The server cleared its clipboard (an empty format list).
    public var onClipboardCleared: (() -> Void)?
    /// The server's certificate needs the user's decision. Called on the main
    /// thread; the connection waits until the reply closure is called (once).
    /// When not set, such certificates are rejected.
    public var onCertificateVerify: ((RDPCertificateInfo, @escaping @Sendable (RDPCertificateDecision) -> Void) -> Void)?

    public init() {}

    // MARK: - Lifecycle

    /// Create the session and start the connection on a background thread.
    public func start(config: RDPConnectionConfig) {
        lock.lock()
        guard handle == nil, !workerStarted else {
            lock.unlock()
            return
        }
        lock.unlock()

        let cHostname = config.hostname.withCString { strdup($0) }
        let cUsername = config.username.isEmpty ? nil : config.username.withCString { strdup($0) }
        let cPassword = config.password.isEmpty ? nil : config.password.withCString { strdup($0) }
        let cDomain = config.domain.isEmpty ? nil : config.domain.withCString { strdup($0) }
        let cConfigPath = config.configPath.map { $0.withCString { strdup($0) } } ?? nil

        var cConfig = redeep_config_t(
            hostname: cHostname,
            port: config.port,
            username: cUsername,
            password: cPassword,
            domain: cDomain,
            desktop_width: config.desktopWidth,
            desktop_height: config.desktopHeight,
            color_depth: config.colorDepth,
            auto_logon: config.autoLogon,
            grab_mouse: config.grabMouse,
            software_gdi: config.softwareGdi,
            accept_all_certificates: config.acceptAllCertificates,
            fullscreen: config.fullscreen,
            admin_session: config.adminSession,
            config_path: cConfigPath
        )

        let created = redeep_session_create(&cConfig)
        if let cHostname { free(cHostname) }
        if let cUsername { free(cUsername) }
        if let cPassword { free(cPassword) }
        if let cDomain { free(cDomain) }
        if let cConfigPath { free(cConfigPath) }

        guard let created else {
            onStateChange?(.failed)
            return
        }

        lock.lock()
        handle = created
        workerStarted = true
        lock.unlock()

        callbackBox.session = self
        var callbacks = redeep_callbacks_t()
        callbacks.on_display_update = onDisplayUpdateTrampoline
        callbacks.on_desktop_resize = onDesktopResizeTrampoline
        callbacks.on_pointer_set = onPointerSetTrampoline
        callbacks.on_pointer_null = onPointerNullTrampoline
        callbacks.on_pointer_default = onPointerDefaultTrampoline
        callbacks.on_pointer_position = onPointerPositionTrampoline
        callbacks.on_auth_request = onAuthRequestTrampoline
        callbacks.on_certificate_verify = onCertificateVerifyTrampoline
        callbacks.on_state_change = onStateChangeTrampoline
        callbacks.on_logon_error = onLogonErrorTrampoline
        callbacks.on_resize_supported = onResizeSupportedTrampoline
        callbacks.on_clipboard_received = onClipboardReceivedTrampoline
        callbacks.on_clipboard_cleared = onClipboardClearedTrampoline
        callbacks.on_connect_error = onConnectErrorTrampoline

        let box = Unmanaged.passRetained(callbackBox)
        lock.lock()
        callbackBoxUnmanaged = box
        lock.unlock()
        redeep_session_set_callbacks(created, &callbacks, box.toOpaque())

        // The worker holds the session strongly — it owns the session handle
        // and frees it on exit, so no one can use a freed handle.
        let worker = Thread { [self] in
            defer { self.markWorkerFinished() }
            guard let h = self.currentHandle() else { return }
            _ = redeep_session_start(h)
            self.freeSession(h)
        }
        worker.name = "redeep-rdp-worker"
        worker.qualityOfService = .userInitiated
        worker.start()
    }

    /// Request disconnect. Safe to call from any thread.
    public func stop() {
        // Release a session thread waiting on a certificate prompt first, or
        // it could never notice the stop.
        lock.lock()
        stopRequested = true
        let prompt = pendingCertificatePrompt
        pendingCertificatePrompt = nil
        lock.unlock()
        prompt?.resolve(.reject)

        guard let handle = currentHandle() else { return }
        redeep_session_stop(handle)
    }

    /// Ask the app about a certificate and wait for the answer. Called on the
    /// session thread by the certificate callback.
    func requestCertificateDecision(_ info: RDPCertificateInfo) -> RDPCertificateDecision {
        let key = TrustedCertificate(host: info.host, port: info.port, fingerprint: info.fingerprint)
        let prompt = CertificatePrompt()
        lock.lock()
        guard !stopRequested else {
            lock.unlock()
            return .reject
        }
        if !info.fingerprint.isEmpty, trustedOnce.contains(key) {
            lock.unlock()
            return .trustOnce
        }
        pendingCertificatePrompt = prompt
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self, let handler = self.onCertificateVerify else {
                prompt.resolve(.reject)
                return
            }
            handler(info) { decision in prompt.resolve(decision) }
        }
        let decision = prompt.wait()

        lock.lock()
        if pendingCertificatePrompt === prompt {
            pendingCertificatePrompt = nil
        }
        if decision == .trustOnce {
            trustedOnce.insert(key)
        }
        lock.unlock()
        return decision
    }

    /// Request teardown and wait briefly for the worker to finish.
    ///
    /// The worker thread performs the actual teardown (freeing the handle), so
    /// this never blocks for long and never frees the handle while the worker
    /// is still using it. If the worker is stuck (e.g. in a slow connect), the
    /// wait is bounded — the worker frees the handle when it eventually exits.
    public func destroy() {
        stop()
        if isWorkerStarted() {
            _ = workerFinished.wait(timeout: .now() + 0.5)
        }
    }

    private func currentHandle() -> OpaquePointer? {
        lock.lock()
        defer { lock.unlock() }
        return handle
    }

    private func isWorkerStarted() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return workerStarted
    }

    /// Called on the worker thread when it exits. Releases the callback box
    /// (retained via Unmanaged.passRetained) and signals the semaphore.
    private func markWorkerFinished() {
        lock.lock()
        if let box = callbackBoxUnmanaged {
            box.release()
            callbackBoxUnmanaged = nil
        }
        lock.unlock()
        workerFinished.signal()
    }

    /// Called on the worker thread after the run loop exits.
    private func freeSession(_ h: OpaquePointer) {
        redeep_session_free(h)
        lock.lock()
        if handle == h {
            handle = nil
        }
        lock.unlock()
    }
    // MARK: - Input

    /// Send a mouse event. `flags` is a combination of PTR_FLAGS_*.
    public func sendMouseEvent(flags: UInt16, x: UInt16, y: UInt16) {
        guard let handle = currentHandle() else { return }
        redeep_session_send_mouse_event(handle, flags, x, y)
    }

    /// Send a keyboard event for a macOS virtual key code.
    public func sendKeyboardEvent(down: Bool, macKeyCode: UInt16) {
        guard let handle = currentHandle() else { return }
        let flags: UInt16 = down ? 0x4000 : 0x8000  // KBD_FLAGS_DOWN / RELEASE
        redeep_session_send_keyboard_event(handle, flags, macKeyCode)
    }

    /// Send a modifier key event (RDP scancode, e.g. 0x2A for LSHIFT).
    public func sendModifierEvent(scancode: UInt8, down: Bool) {
        guard let handle = currentHandle() else { return }
        redeep_session_send_modifier_event(handle, scancode, down)
    }

    /// Release all tracked modifier keys.
    public func releaseKeys() {
        guard let handle = currentHandle() else { return }
        redeep_session_release_keys(handle)
    }

    // MARK: - Framebuffer

    /// Read the current framebuffer (owned by the session — do NOT free).
    public func framebuffer() -> (buffer: UnsafePointer<UInt8>?, stride: Int, width: Int, height: Int, bytesPerPixel: Int)? {
        guard let handle = currentHandle() else { return nil }
        var buffer: UnsafePointer<UInt8>?
        var stride: UInt32 = 0
        var width: UInt32 = 0
        var height: UInt32 = 0
        var bytesPerPixel: UInt32 = 0
        let ok = redeep_session_get_framebuffer(handle, &buffer, &stride, &width, &height, &bytesPerPixel)
        guard ok else { return nil }
        return (buffer, Int(stride), Int(width), Int(height), Int(bytesPerPixel))
    }

    /// Consume the dirty rect from the last EndPaint. Returns nil if none.
    public func consumeDirtyRect() -> CGRect? {
        guard let handle = currentHandle() else { return nil }
        var x: Int32 = 0
        var y: Int32 = 0
        var w: UInt32 = 0
        var h: UInt32 = 0
        let ok = redeep_session_get_dirty_rect(handle, &x, &y, &w, &h)
        guard ok else { return nil }
        return CGRect(x: Int(x), y: Int(y), width: Int(w), height: Int(h))
    }

    /// Resize the desktop (Swift must also resize the view).
    public func resize(width: UInt32, height: UInt32) -> Bool {
        guard let handle = currentHandle() else { return false }
        return redeep_session_resize(handle, width, height)
    }

    /// Request the host to resize the desktop (client-initiated).
    ///
    /// Sends a Display Control monitor-layout request; the server responds
    /// with a desktop-resize event delivered through `onDesktopResized`.
    /// Returns false when the host does not support dynamic resizing.
    public func resizeTo(width: UInt32, height: UInt32) -> Bool {
        guard let handle = currentHandle() else { return false }
        let sent = redeep_session_resize_to(handle, width, height)
        sessionLog.notice("asked the host to resize to \(width)×\(height) (sent: \(sent))")
        return sent
    }

    /// Current desktop size (if connected).
    public func desktopSize() -> (width: UInt32, height: UInt32)? {
        guard let handle = currentHandle() else { return nil }
        var buffer: UnsafePointer<UInt8>?
        var stride: UInt32 = 0
        var width: UInt32 = 0
        var height: UInt32 = 0
        var bytesPerPixel: UInt32 = 0
        guard redeep_session_get_framebuffer(handle, &buffer, &stride, &width, &height, &bytesPerPixel) else { return nil }
        return (width, height)
    }

    // MARK: - Clipboard

    /// Set the local clipboard text (UTF-8). The shim stores the text and
    /// advertises it to the host (a CF_UNICODETEXT format).
    public func setClipboardText(_ text: String) {
        guard let handle = currentHandle() else { return }
        let utf8 = Array(text.utf8)
        utf8.withUnsafeBufferPointer { ptr in
            redeep_session_set_clipboard_text(handle, ptr.baseAddress, UInt32(ptr.count))
        }
    }

    /// Clear the local clipboard text and advertise an empty clipboard.
    public func clearClipboard() {
        guard let handle = currentHandle() else { return }
        redeep_session_clear_clipboard(handle)
    }
}
