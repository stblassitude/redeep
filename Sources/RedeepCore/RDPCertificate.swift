import Foundation

/// A server certificate FreeRDP could not verify on its own: it is not signed
/// by a trusted CA and was not stored before, or it differs from the one
/// stored for this host.
public struct RDPCertificateInfo: Sendable, Equatable {
    /// The certificate stored for this host before, when it has changed.
    public struct Previous: Sendable, Equatable {
        public var subject: String
        public var issuer: String
        public var fingerprint: String

        public init(subject: String, issuer: String, fingerprint: String) {
            self.subject = subject
            self.issuer = issuer
            self.fingerprint = fingerprint
        }
    }

    public var host: String
    public var port: UInt16
    public var commonName: String
    public var subject: String
    public var issuer: String
    /// The certificate's fingerprint as FreeRDP reports it (e.g. a SHA-256
    /// hash in hex with colons).
    public var fingerprint: String
    /// FreeRDP's VERIFY_CERT_FLAG_* bits.
    public var flags: UInt32
    /// The stored certificate, when this one replaces it.
    public var previous: Previous?

    public init(
        host: String,
        port: UInt16,
        commonName: String,
        subject: String,
        issuer: String,
        fingerprint: String,
        flags: UInt32,
        previous: Previous? = nil
    ) {
        self.host = host
        self.port = port
        self.commonName = commonName
        self.subject = subject
        self.issuer = issuer
        self.fingerprint = fingerprint
        self.flags = flags
        self.previous = previous
    }

    /// The certificate differs from the one stored for this host.
    public var hasChanged: Bool { previous != nil || flags & Flag.changed != 0 }
    /// The certificate's name does not match the host name connected to.
    public var nameMismatch: Bool { flags & Flag.mismatch != 0 }
    /// The certificate belongs to an RD Gateway, not the host itself.
    public var isGateway: Bool { flags & Flag.gateway != 0 }
    /// The certificate was presented after a server redirection.
    public var isRedirect: Bool { flags & Flag.redirect != 0 }

    /// FreeRDP's VERIFY_CERT_FLAG_* values (freerdp/freerdp.h).
    enum Flag {
        static let redirect: UInt32 = 0x10
        static let gateway: UInt32 = 0x20
        static let changed: UInt32 = 0x40
        static let mismatch: UInt32 = 0x80
    }
}

/// The answer to a certificate prompt. The raw values are what FreeRDP's
/// certificate callbacks return.
public enum RDPCertificateDecision: UInt32, Sendable {
    /// Do not connect.
    case reject = 0
    /// Accept and store the certificate: later connections accept it without asking.
    case trustAlways = 1
    /// Accept the certificate for this connection only.
    case trustOnce = 2
}

/// One pending certificate prompt. The session thread waits in `wait()`
/// until `resolve(_:)` is called — by the app's answer, or by `stop()` so a
/// closed window never leaves the thread waiting. Only the first answer counts.
final class CertificatePrompt: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var decision: RDPCertificateDecision = .reject
    private var resolved = false

    func resolve(_ decision: RDPCertificateDecision) {
        lock.lock()
        defer { lock.unlock() }
        guard !resolved else { return }
        resolved = true
        self.decision = decision
        semaphore.signal()
    }

    func wait() -> RDPCertificateDecision {
        semaphore.wait()
        lock.lock()
        defer { lock.unlock() }
        return decision
    }
}
