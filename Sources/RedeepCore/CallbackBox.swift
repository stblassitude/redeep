import Foundation
import CoreGraphics
import CFreeRDP

/// Holds the Swift-side callbacks invoked by the C shim.
/// The shim passes this box as the `void* ctx` argument to every callback.
final class CallbackBox: @unchecked Sendable {
    weak var session: RDPSession?
    /// Frames drawn so far (session thread only), for the diagnostics log.
    var frameCount = 0
}

private func box(_ ctx: UnsafeMutableRawPointer?) -> CallbackBox? {
    guard let ctx else { return nil }
    return Unmanaged<CallbackBox>.fromOpaque(ctx).takeUnretainedValue()
}

func onDisplayUpdateTrampoline(_ ctx: UnsafeMutableRawPointer?, _ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32) {
    guard let box = box(ctx) else { return }
    box.frameCount += 1
    if box.frameCount == 1 {
        sessionLog.notice("first frame from the host: \(w)×\(h) at \(x),\(y)")
    }
    let rect = CGRect(x: Int(x), y: Int(y), width: Int(w), height: Int(h))
    DispatchQueue.main.async { box.session?.onFrameUpdated?(rect) }
}

func onDesktopResizeTrampoline(_ ctx: UnsafeMutableRawPointer?, _ width: UInt32, _ height: UInt32) {
    guard let box = box(ctx) else { return }
    sessionLog.notice("host resized the desktop to \(width)×\(height)")
    DispatchQueue.main.async { box.session?.onDesktopResized?(width, height) }
}

func onPointerSetTrampoline(_ ctx: UnsafeMutableRawPointer?, _ rgba: UnsafePointer<UInt8>?, _ width: UInt32, _ height: UInt32, _ hotspotX: Int32, _ hotspotY: Int32) {
    guard let box = box(ctx) else { return }
    let size = Int(width) * Int(height) * 4
    let data: Data?
    if let rgba, size > 0 {
        data = Data(bytes: rgba, count: size)
    } else {
        data = nil
    }
    DispatchQueue.main.async { box.session?.onRemoteCursorSet?(data ?? Data(), Int32(width), Int32(height), hotspotX, hotspotY) }
}

func onPointerNullTrampoline(_ ctx: UnsafeMutableRawPointer?) {
    guard let box = box(ctx) else { return }
    DispatchQueue.main.async { box.session?.onRemoteCursorNull?() }
}

func onPointerDefaultTrampoline(_ ctx: UnsafeMutableRawPointer?) {
    guard let box = box(ctx) else { return }
    DispatchQueue.main.async { box.session?.onRemoteCursorDefault?() }
}

func onPointerPositionTrampoline(_ ctx: UnsafeMutableRawPointer?, _ x: UInt32, _ y: UInt32) {
    guard let box = box(ctx) else { return }
    DispatchQueue.main.async { box.session?.onRemoteCursorPosition?(x, y) }
}

func onAuthRequestTrampoline(_ ctx: UnsafeMutableRawPointer?) -> Bool {
    guard let _ = box(ctx) else { return false }
    // No interactive prompting in v1 — the caller's credentials are used.
    return true
}

/// Runs on the session thread and blocks it until the user has decided.
/// Only reached when "Automatically accept any server certificate" is off — the shim accepts
/// every certificate itself otherwise.
func onCertificateVerifyTrampoline(
    _ ctx: UnsafeMutableRawPointer?,
    _ host: UnsafePointer<CChar>?, _ port: UInt16,
    _ commonName: UnsafePointer<CChar>?, _ subject: UnsafePointer<CChar>?,
    _ issuer: UnsafePointer<CChar>?, _ fingerprint: UnsafePointer<CChar>?,
    _ oldSubject: UnsafePointer<CChar>?, _ oldIssuer: UnsafePointer<CChar>?,
    _ oldFingerprint: UnsafePointer<CChar>?, _ flags: UInt32
) -> UInt32 {
    guard let box = box(ctx), let session = box.session else {
        return RDPCertificateDecision.reject.rawValue
    }
    func string(_ p: UnsafePointer<CChar>?) -> String { p.map { String(cString: $0) } ?? "" }
    var previous: RDPCertificateInfo.Previous?
    if oldSubject != nil || oldIssuer != nil || oldFingerprint != nil {
        previous = .init(subject: string(oldSubject), issuer: string(oldIssuer), fingerprint: string(oldFingerprint))
    }
    let info = RDPCertificateInfo(
        host: string(host),
        port: port,
        commonName: string(commonName),
        subject: string(subject),
        issuer: string(issuer),
        fingerprint: string(fingerprint),
        flags: flags,
        previous: previous
    )
    return session.requestCertificateDecision(info).rawValue
}

func onStateChangeTrampoline(_ ctx: UnsafeMutableRawPointer?, _ state: Int32) {
    guard let box = box(ctx) else { return }
    let mapped: RDPConnectionState
    switch state {
    case 0: mapped = .connecting
    case 1: mapped = .authenticating
    case 2: mapped = .connected
    case 3: mapped = .disconnected
    default: mapped = .failed
    }
    sessionLog.notice("state \(mapped.rawValue, privacy: .public)")
    DispatchQueue.main.async { box.session?.onStateChange?(mapped) }
}

func onLogonErrorTrampoline(_ ctx: UnsafeMutableRawPointer?, _ data: UInt32, _ type: UInt32) {
    guard let box = box(ctx) else { return }
    DispatchQueue.main.async { box.session?.onLogOnError?(data, type) }
}

func onResizeSupportedTrampoline(_ ctx: UnsafeMutableRawPointer?, _ supported: Bool) {
    guard let box = box(ctx) else { return }
    sessionLog.notice("host \(supported ? "supports" : "does not support", privacy: .public) dynamic resizing")
    DispatchQueue.main.async { box.session?.onResizeSupported?(supported) }
}

func onClipboardReceivedTrampoline(_ ctx: UnsafeMutableRawPointer?, _ formatId: UInt32, _ data: UnsafePointer<UInt8>?, _ size: UInt32) {
    guard let box = box(ctx), let data, size > 0 else { return }
    let copy = Data(bytes: data, count: Int(size))
    DispatchQueue.main.async { box.session?.onClipboardReceived?(formatId, copy) }
}

func onClipboardClearedTrampoline(_ ctx: UnsafeMutableRawPointer?) {
    guard let box = box(ctx) else { return }
    DispatchQueue.main.async { box.session?.onClipboardCleared?() }
}

func onConnectErrorTrampoline(_ ctx: UnsafeMutableRawPointer?, _ code: UInt32, _ timedOut: Bool, _ timeoutMs: UInt32, _ name: UnsafePointer<CChar>?, _ description: UnsafePointer<CChar>?) {
    guard let box = box(ctx) else { return }
    let error = RDPConnectError(
        code: code,
        timedOut: timedOut,
        timeoutMilliseconds: timeoutMs,
        name: name.map { String(cString: $0) },
        freeRDPDescription: description.map { String(cString: $0) }
    )
    DispatchQueue.main.async { box.session?.onConnectError?(error) }
}
