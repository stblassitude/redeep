import Foundation
import CoreGraphics
import CFreeRDP

/// A single RDP session, owning the FreeRDP lifecycle on a background thread.
public final class RDPSession: @unchecked Sendable {
    private var handle: OpaquePointer?
    private var workerThread: Thread?
    private let callbackBox = CallbackBox()
    private let workerFinished = DispatchSemaphore(value: 0)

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
    /// Logon error (data = code, type = error type).
    public var onLogOnError: ((UInt32, UInt32) -> Void)?

    public init() {}

    // MARK: - Lifecycle

    /// Create the session and start the connection on a background thread.
    public func start(config: RDPConnectionConfig) {
        guard handle == nil else { return }

        let cHostname = config.hostname.withCString { strdup($0) }
        let cUsername = config.username.isEmpty ? nil : config.username.withCString { strdup($0) }
        let cPassword = config.password.isEmpty ? nil : config.password.withCString { strdup($0) }
        let cDomain = config.domain.isEmpty ? nil : config.domain.withCString { strdup($0) }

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
            fullscreen: config.fullscreen
        )

        let created = redeep_session_create(&cConfig)
        if let cHostname { free(cHostname) }
        if let cUsername { free(cUsername) }
        if let cPassword { free(cPassword) }
        if let cDomain { free(cDomain) }

        guard let created else {
            onStateChange?(.failed)
            return
        }
        handle = created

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

        let box = Unmanaged.passRetained(callbackBox)
        redeep_session_set_callbacks(created, &callbacks, box.toOpaque())

        let worker = Thread { [weak self] in
            defer { self?.workerFinished.signal() }
            guard let self, let h = self.handle else { return }
            _ = redeep_session_start(h)
        }
        worker.name = "redeep-rdp-worker"
        worker.qualityOfService = .userInitiated
        worker.start()
        workerThread = worker
    }

    /// Request disconnect. Safe to call from any thread.
    public func stop() {
        guard let handle else { return }
        redeep_session_stop(handle)
    }

    /// Destroy the session. Waits for the worker thread to finish.
    public func destroy() {
        stop()
        _ = workerFinished.wait(timeout: .now() + 5.0)
        if let handle {
            redeep_session_free(handle)
            self.handle = nil
        }
    }
    // MARK: - Input

    /// Send a mouse event. `flags` is a combination of PTR_FLAGS_*.
    public func sendMouseEvent(flags: UInt16, x: UInt16, y: UInt16) {
        guard let handle else { return }
        redeep_session_send_mouse_event(handle, flags, x, y)
    }

    /// Send a keyboard event for a macOS virtual key code.
    public func sendKeyboardEvent(down: Bool, macKeyCode: UInt16) {
        guard let handle else { return }
        let flags: UInt16 = down ? 0x4000 : 0x8000  // KBD_FLAGS_DOWN / RELEASE
        redeep_session_send_keyboard_event(handle, flags, macKeyCode)
    }

    /// Send a modifier key event (RDP scancode, e.g. 0x2A for LSHIFT).
    public func sendModifierEvent(scancode: UInt8, down: Bool) {
        guard let handle else { return }
        redeep_session_send_modifier_event(handle, scancode, down)
    }

    /// Release all tracked modifier keys.
    public func releaseKeys() {
        guard let handle else { return }
        redeep_session_release_keys(handle)
    }

    // MARK: - Framebuffer

    /// Read the current framebuffer (owned by the session — do NOT free).
    public func framebuffer() -> (buffer: UnsafePointer<UInt8>?, stride: Int, width: Int, height: Int, bytesPerPixel: Int)? {
        guard let handle else { return nil }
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
        guard let handle else { return nil }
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
        guard let handle else { return false }
        return redeep_session_resize(handle, width, height)
    }

    /// Current desktop size (if connected).
    public func desktopSize() -> (width: UInt32, height: UInt32)? {
        guard let handle else { return nil }
        var buffer: UnsafePointer<UInt8>?
        var stride: UInt32 = 0
        var width: UInt32 = 0
        var height: UInt32 = 0
        var bytesPerPixel: UInt32 = 0
        guard redeep_session_get_framebuffer(handle, &buffer, &stride, &width, &height, &bytesPerPixel) else { return nil }
        return (width, height)
    }
}
