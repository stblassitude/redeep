import AppKit
import SwiftUI

/// Applies the window-scaling commands to one session window.
///
/// Scaling mode (host does not support framebuffer resize): the framebuffer is
/// drawn scaled to the window; the window keeps the desktop's aspect ratio.
/// The reset/increase/decrease commands resize the window — and so the
/// framebuffer scale — in this mode.
///
/// Resizable mode (host supports framebuffer resize): the window can be any
/// size; the framebuffer follows the window via the host. The scale commands
/// are disabled in this mode.
@MainActor
final class SessionScaleTarget {
    let window: NSWindow
    /// The desktop size the host uses — follows the host when it resizes.
    var desktopSize: CGSize

    /// Whether the host supports dynamic framebuffer resizing. When true, the
    /// window is in resizable mode and the scale commands do nothing.
    var resizeSupported = false {
        didSet {
            guard resizeSupported != oldValue else { return }
            onResizeSupportedChanged?()
        }
    }

    /// Called when `resizeSupported` changes — the Window-menu controller
    /// re-reads `isScalingMode` after this fires.
    var onResizeSupportedChanged: (@MainActor () -> Void)?

    init(window: NSWindow, desktopSize: CGSize) {
        self.window = window
        self.desktopSize = desktopSize
    }

    /// The window is in scaling mode when the host does not support resizing.
    var isScalingMode: Bool { !resizeSupported }

    /// The framebuffer scale in the window: content size / desktop size.
    var currentScale: CGFloat {
        let content = window.contentLayoutRect.size
        guard desktopSize.width > 0, content.width > 0 else { return 1 }
        return content.width / desktopSize.width
    }

    /// Reset the framebuffer to 100% scale: grow or shrink the window so the
    /// framebuffer scales to 100%. Only applied when the result fits the
    /// screen (a window larger than the screen is never produced).
    func resetTo100Percent() { applyScale(1.0) }

    /// Increase the framebuffer scale by 10%.
    func increaseScale() { applyScale(currentScale * 1.10) }

    /// Decrease the framebuffer scale by 10%.
    func decreaseScale() { applyScale(currentScale * 0.90) }

    private func applyScale(_ scale: CGFloat) {
        guard isScalingMode, scale > 0 else { return }

        let newContent = CGSize(width: desktopSize.width * scale, height: desktopSize.height * scale)
        let chrome = chromeSize()
        let newOutside = CGSize(width: newContent.width + chrome.width, height: newContent.height + chrome.height)
        guard fitsOnScreen(newOutside) else { return }

        // Keep the window's center when it grows or shrinks.
        let frame = window.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        window.setFrame(NSRect(
            x: center.x - newOutside.width / 2,
            y: center.y - newOutside.height / 2,
            width: newOutside.width,
            height: newOutside.height
        ), display: true)
    }

    /// The window chrome — the difference between the outside frame and the
    /// content rectangle (title bar + borders).
    private func chromeSize() -> NSSize {
        let content = window.contentLayoutRect.size
        return NSSize(
            width: max(window.frame.size.width - content.width, 0),
            height: max(window.frame.size.height - content.height, 0)
        )
    }

    /// Whether a window of `size` (outside) fits the visible frame of the
    /// screen the window is on.
    private func fitsOnScreen(_ size: NSSize) -> Bool {
        guard let screen = window.screen ?? NSScreen.main else { return true }
        return size.width <= screen.visibleFrame.width && size.height <= screen.visibleFrame.height
    }
}

/// Tracks the frontmost session window so the Window menu's scale commands
/// can target it.
///
/// The Window menu is app-wide, but the scale commands only make sense for a
/// session window that is in scaling mode. The controller follows focus: when
/// the key window is a session window it publishes `isScalingMode` accordingly.
@MainActor
final class SessionScaleController: ObservableObject {
    @Published private(set) var isScalingMode = false

    private var targets: [ObjectIdentifier: SessionScaleTarget] = [:]
    private var frontmostWindow: NSWindow?
    private var keyObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?

    init() {
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncTarget(NSApp.keyWindow)
            }
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let key = (note.object as? NSWindow).map(ObjectIdentifier.init)
            Task { @MainActor in
                self?.removeTarget(for: key)
            }
        }
    }

    isolated deinit {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    /// Register a session window's scaling target.
    func register(window: NSWindow, target: SessionScaleTarget) {
        targets[ObjectIdentifier(window)] = target
        target.onResizeSupportedChanged = { [weak self] in self?.update() }
        syncTarget(NSApp.keyWindow)
    }

    /// Remove a session window's scaling target.
    func unregister(window: NSWindow) {
        targets[ObjectIdentifier(window)] = nil
        syncTarget(NSApp.keyWindow)
    }

    private func syncTarget(_ window: NSWindow?) {
        guard frontmostWindow !== window else {
            // Same window — only re-check the flag.
            update()
            return
        }
        frontmostWindow = window
        update()
    }

    private func removeTarget(for key: ObjectIdentifier?) {
        guard let key, let target = targets.removeValue(forKey: key) else { return }
        target.onResizeSupportedChanged = nil
        if frontmostWindow.map(ObjectIdentifier.init) == key {
            frontmostWindow = nil
        }
        syncTarget(NSApp.keyWindow)
    }

    private func update() {
        let mode = frontmostWindow.flatMap { targets[ObjectIdentifier($0)] }?.isScalingMode ?? false
        if isScalingMode != mode {
            isScalingMode = mode
        }
    }

    private var frontmostTarget: SessionScaleTarget? {
        frontmostWindow.flatMap { targets[ObjectIdentifier($0)] }
    }

    func resetTo100Percent() { frontmostTarget?.resetTo100Percent() }
    func increaseScale() { frontmostTarget?.increaseScale() }
    func decreaseScale() { frontmostTarget?.decreaseScale() }
}

