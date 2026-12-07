import AppKit
import CoreGraphics

/// The NSView that renders the RDP framebuffer and forwards input.
public final class RDPView: NSView {
    // MARK: - Session

    private weak var session: RDPSession?
    /// Whether the session is currently connected (input forwarding gate).
    public private(set) var isConnected = false

    // MARK: - Layout

    /// The natural size SwiftUI uses to size the window. Set by the session
    /// view to the fit size (desktop size, scaled down to fit the screen).
    public var intrinsicSize: NSSize = NSSize(width: 1280, height: 800)

    override public var intrinsicContentSize: NSSize {
        intrinsicSize
    }

    // MARK: - Rendering state

    private let colorSpace: CGColorSpace
    private var bitmapContext: CGContext?
    private var remoteCursor: NSCursor?
    private var defaultCursor: NSCursor?

    // MARK: - Keyboard state

    private var kbdModFlags: NSEvent.ModifierFlags = []

    public init(session: RDPSession) {
        self.session = session
        self.colorSpace = CGColorSpaceCreateDeviceRGB()
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: 1280, height: 800)))

        wantsLayer = true
        layer?.isOpaque = true
        layer?.backgroundColor = NSColor.black.cgColor

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .enabledDuringMouseDrag, .activeAlways],
            owner: self,
            userInfo: nil
        ))

        defaultCursor = NSCursor.arrow
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Framebuffer management

    /// (Re)create the CGBitmapContext from the session's framebuffer.
    public func ensureBitmapContext() {
        guard let session, let fb = session.framebuffer(), let buffer = fb.buffer else {
            bitmapContext = nil
            return
        }

        // FreeRDP's primary buffer is a XRGB32 framebuffer: memory layout
        // [X, R, G, B] (padding byte first, then R, G, B).
        // CGBitmapInfo must therefore describe a 32-bit big-endian word whose
        // most significant bits (the X padding) are ignored.
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageByteOrderInfo.order32Big.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)

        bitmapContext = CGContext(
            data: UnsafeMutableRawPointer(mutating: buffer),
            width: fb.width,
            height: fb.height,
            bitsPerComponent: 8,
            bytesPerRow: fb.stride,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }

    /// Called when the server resizes the desktop.
    public func sessionDidResizeDesktop(width: UInt32, height: UInt32) {
        // Release the old context (it points into the old framebuffer) BEFORE
        // the framebuffer is reallocated by gdi_resize.
        bitmapContext = nil
        _ = session?.resize(width: width, height: height)
        ensureBitmapContext()
        needsDisplay = true
    }

    /// Called when the session connects.
    public func sessionDidConnect() {
        ensureBitmapContext()
        isConnected = true
        needsDisplay = true
    }

    /// Called when the session disconnects.
    public func sessionDidDisconnect() {
        isConnected = false
        releaseKeyboardModifiers()
        bitmapContext = nil
        needsDisplay = true
    }

    // MARK: - Cursor

    public func sessionDidSetRemoteCursor(data: Data, width: Int32, height: Int32, hotspotX: Int32, hotspotY: Int32) {
        guard width > 0, height > 0 else { return }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        // The cursor is rendered by FreeRDP as RGBA32: memory layout [R, G, B, A]
        // (non-premultiplied).
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageByteOrderInfo.order32Big.rawValue | CGImageAlphaInfo.last.rawValue)

        guard let cgImage = data.withUnsafeBytes({ (ptr: UnsafeRawBufferPointer) -> CGImage? in
            guard let base = ptr.baseAddress else { return nil }
            let nsData = NSData(bytes: base, length: ptr.count)
            guard let provider = CGDataProvider(data: nsData) else { return nil }
            return CGImage(
                width: Int(width),
                height: Int(height),
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: Int(width) * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        }) else { return }

        let image = NSImage(cgImage: cgImage, size: NSSize(width: Int(width), height: Int(height)))
        remoteCursor = NSCursor(image: image, hotSpot: NSPoint(x: Int(hotspotX), y: Int(hotspotY)))
        needsDisplay = true
    }

    public func sessionDidSetRemoteCursorNull() {
        remoteCursor = nil
        needsDisplay = true
    }

    public func sessionDidSetRemoteCursorDefault() {
        remoteCursor = nil
        needsDisplay = true
    }

    public func sessionDidSetRemoteCursorPosition(x: UInt32, y: UInt32) {
        // Remote cursor position is tracked by the server; we don't draw it.
    }

    override public var acceptsFirstResponder: Bool { true }

    override public func resetCursorRects() {
        super.resetCursorRects()
        if let remoteCursor {
            addCursorRect(bounds, cursor: remoteCursor)
        } else {
            addCursorRect(bounds, cursor: defaultCursor ?? NSCursor.arrow)
        }
    }

    // MARK: - Drawing

    override public func draw(_ dirtyRect: NSRect) {
        guard let bitmapContext,
              let cgImage = bitmapContext.makeImage(),
              let viewCG = NSGraphicsContext.current?.cgContext else {
            NSColor.black.setFill()
            bounds.fill()
            return
        }

        let imageSize = NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let drawSize = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let origin = NSPoint(
            x: (bounds.width - drawSize.width) / 2,
            y: (bounds.height - drawSize.height) / 2
        )

        viewCG.saveGState()
        viewCG.setFillColor(NSColor.black.cgColor)
        viewCG.fill(bounds)
        viewCG.draw(cgImage, in: NSRect(origin: origin, size: drawSize))
        viewCG.restoreGState()
    }

    // MARK: - Input

    /// Convert a view point to desktop coordinates (RDP top-left origin).
    private func desktopCoordinates(for viewPoint: CGPoint) -> (x: UInt16, y: UInt16) {
        guard let session, let fb = session.framebuffer() else { return (0, 0) }

        let imageSize = NSSize(width: CGFloat(fb.width), height: CGFloat(fb.height))
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let drawSize = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let origin = NSPoint(
            x: (bounds.width - drawSize.width) / 2,
            y: (bounds.height - drawSize.height) / 2
        )

        let relativeX = viewPoint.x - origin.x
        let relativeY = viewPoint.y - origin.y

        let desktopX = Int(relativeX / scale)
        // Flip Y: Cocoa origin bottom-left, RDP origin top-left.
        let desktopY = Int(imageSize.height - relativeY / scale)

        let clampedX = min(max(desktopX, 0), fb.width - 1)
        let clampedY = min(max(desktopY, 0), fb.height - 1)
        return (UInt16(clampedX), UInt16(clampedY))
    }

    override public func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        session.sendMouseEvent(flags: 0x0800, x: x, y: y)  // PTR_FLAGS_MOVE
    }

    override public func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        session.sendMouseEvent(flags: 0x0800, x: x, y: y)
    }

    override public func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        session.sendMouseEvent(flags: 0x8000 | 0x1000, x: x, y: y)  // DOWN|BUTTON1
    }

    override public func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        session.sendMouseEvent(flags: 0x1000, x: x, y: y)  // BUTTON1
    }

    override public func rightMouseDown(with event: NSEvent) {
        super.rightMouseDown(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        session.sendMouseEvent(flags: 0x8000 | 0x2000, x: x, y: y)  // DOWN|BUTTON2
    }

    override public func rightMouseUp(with event: NSEvent) {
        super.rightMouseUp(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        session.sendMouseEvent(flags: 0x2000, x: x, y: y)  // BUTTON2
    }

    override public func otherMouseDown(with event: NSEvent) {
        super.otherMouseDown(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        if event.buttonNumber >= 2 {
            session.sendMouseEvent(flags: 0x8000 | 0x4000, x: x, y: y)  // DOWN|BUTTON3
        }
    }

    override public func otherMouseUp(with event: NSEvent) {
        super.otherMouseUp(with: event)
        guard isConnected, let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        let (x, y) = desktopCoordinates(for: point)
        if event.buttonNumber >= 2 {
            session.sendMouseEvent(flags: 0x4000, x: x, y: y)  // BUTTON3
        }
    }

    override public func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        guard isConnected, let session else { return }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY

        var flags: UInt16 = 0
        var units: UInt16 = 0

        if abs(dy) > 0.5 {
            flags = 0x0200  // PTR_FLAGS_WHEEL
            units = UInt16(min(abs(dy) * 2, 0xFF))
            if dy < 0 { flags |= 0x0100 }  // PTR_FLAGS_WHEEL_NEGATIVE
        } else if abs(dx) > 0.5 {
            flags = 0x0400  // PTR_FLAGS_HWHEEL
            units = UInt16(min(abs(dx) * 2, 0xFF))
            if dx > 0 { flags |= 0x0100 }
        } else {
            return
        }

        if flags & 0x0100 != 0 {
            units = 0x100 - units
        }

        session.sendMouseEvent(flags: flags | units, x: 0, y: 0)
    }

    // MARK: - Keyboard

    override public func keyDown(with event: NSEvent) {
        super.keyDown(with: event)
        guard isConnected, let session else { return }
        updateModifierFlags(with: event)
        session.sendKeyboardEvent(down: true, macKeyCode: UInt16(event.keyCode))
    }

    override public func keyUp(with event: NSEvent) {
        super.keyUp(with: event)
        guard isConnected, let session else { return }
        updateModifierFlags(with: event)
        session.sendKeyboardEvent(down: false, macKeyCode: UInt16(event.keyCode))
    }

    private func updateModifierFlags(with event: NSEvent) {
        guard let session else { return }
        let modFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Caps lock toggles both press and release.
        if modFlags.contains(.capsLock) != kbdModFlags.contains(.capsLock) {
            session.sendModifierEvent(scancode: 0x3A, down: true)
            session.sendModifierEvent(scancode: 0x3A, down: false)
        }
        if modFlags.contains(.shift) != kbdModFlags.contains(.shift) {
            session.sendModifierEvent(scancode: 0x2A, down: modFlags.contains(.shift))
        }
        if modFlags.contains(.control) != kbdModFlags.contains(.control) {
            session.sendModifierEvent(scancode: 0x1D, down: modFlags.contains(.control))
        }
        if modFlags.contains(.option) != kbdModFlags.contains(.option) {
            session.sendModifierEvent(scancode: 0x38, down: modFlags.contains(.option))
        }
        if modFlags.contains(.command) != kbdModFlags.contains(.command) {
            session.sendModifierEvent(scancode: 0x5B, down: modFlags.contains(.command))
        }
        kbdModFlags = modFlags
    }

    private func releaseKeyboardModifiers() {
        guard let session else { return }
        if kbdModFlags.contains(.shift) { session.sendModifierEvent(scancode: 0x2A, down: false) }
        if kbdModFlags.contains(.control) { session.sendModifierEvent(scancode: 0x1D, down: false) }
        if kbdModFlags.contains(.option) { session.sendModifierEvent(scancode: 0x38, down: false) }
        if kbdModFlags.contains(.command) { session.sendModifierEvent(scancode: 0x5B, down: false) }
        kbdModFlags = []
    }
}
