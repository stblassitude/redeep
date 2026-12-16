import Foundation

/// Why a connection attempt failed, as FreeRDP reported it.
public struct RDPConnectError: Sendable, Equatable {
    /// FreeRDP's last error: error class << 16 | error type.
    public var code: UInt32
    /// The TCP connect ran into its timeout (rather than being refused).
    public var timedOut: Bool
    /// The TCP connect timeout in effect, in milliseconds.
    public var timeoutMilliseconds: UInt32
    /// FreeRDP's name for the code, e.g. `ERRCONNECT_CONNECT_FAILED`.
    public var name: String?
    /// FreeRDP's own text for the code — the fallback for codes not mapped here.
    public var freeRDPDescription: String?

    public init(code: UInt32, timedOut: Bool = false, timeoutMilliseconds: UInt32 = 0,
                name: String? = nil, freeRDPDescription: String? = nil) {
        self.code = code
        self.timedOut = timedOut
        self.timeoutMilliseconds = timeoutMilliseconds
        self.name = name
        self.freeRDPDescription = freeRDPDescription
    }

    /// FreeRDP's error classes (the upper 16 bits of `code`).
    private enum ErrorClass: UInt32 {
        case base = 0
        case errInfo = 1   // disconnect reasons sent by the server
        case connect = 2   // ERRCONNECT_* — the client's connection sequence
    }

    /// The ERRCONNECT_* types (the lower 16 bits of a connect-class code).
    private enum Connect: UInt32 {
        case preConnectFailed = 0x01
        case connectUndefined = 0x02
        case postConnectFailed = 0x03
        case dnsError = 0x04
        case dnsNameNotFound = 0x05
        case connectFailed = 0x06
        case mcsConnectInitialError = 0x07
        case tlsConnectFailed = 0x08
        case authenticationFailed = 0x09
        case insufficientPrivileges = 0x0A
        case connectCancelled = 0x0B
        case securityNegoConnectFailed = 0x0C
        case connectTransportFailed = 0x0D
        case passwordExpired = 0x0E
        case passwordCertainlyExpired = 0x0F
        case clientRevoked = 0x10
        case kdcUnreachable = 0x11
        case accountDisabled = 0x12
        case passwordMustChange = 0x13
        case logonFailure = 0x14
        case wrongPassword = 0x15
        case accessDenied = 0x16
        case accountRestriction = 0x17
        case accountLockedOut = 0x18
        case accountExpired = 0x19
        case logonTypeNotGranted = 0x1A
        case noOrMissingCredentials = 0x1B
        case activationTimeout = 0x1C
        case targetBooting = 0x1D
        case hybridRequiredByServer = 0x1E
        case ntlmBlocked = 0x1F
    }

    /// Whether the user cancelled the attempt (no message needed).
    public var isCancelled: Bool {
        code == (ErrorClass.connect.rawValue << 16 | Connect.connectCancelled.rawValue)
    }

    /// A sentence for the user saying what went wrong, naming the host.
    public func message(hostname: String, port: UInt16) -> String {
        let endpoint = "\(hostname):\(port)"
        if timedOut {
            let seconds = Int((Double(timeoutMilliseconds) / 1000).rounded())
            return String(localized: "The connection to \(endpoint) timed out after \(seconds) seconds. The host may be offline, or a firewall may be blocking the port.")
        }

        if code >> 16 == ErrorClass.connect.rawValue, let type = Connect(rawValue: code & 0xFFFF) {
            switch type {
            case .dnsError, .dnsNameNotFound:
                return String(localized: "The host name “\(hostname)” could not be found.")
            case .connectFailed, .connectTransportFailed:
                return String(localized: "Could not connect to \(endpoint). The host refused the connection or could not be reached.")
            case .tlsConnectFailed:
                return String(localized: "The secure (TLS) connection to \(endpoint) could not be established. The certificate may have been rejected.")
            case .securityNegoConnectFailed:
                return String(localized: "\(hostname) and Redeep could not agree on a security protocol.")
            case .hybridRequiredByServer:
                return String(localized: "\(hostname) requires Network Level Authentication (NLA).")
            case .authenticationFailed, .logonFailure, .wrongPassword:
                return String(localized: "\(hostname) rejected the user name or password.")
            case .noOrMissingCredentials:
                return String(localized: "\(hostname) requires a user name and password.")
            case .passwordExpired, .passwordCertainlyExpired:
                return String(localized: "The password has expired.")
            case .passwordMustChange:
                return String(localized: "The password must be changed before you can log on.")
            case .accountDisabled:
                return String(localized: "The account is disabled.")
            case .accountExpired:
                return String(localized: "The account has expired.")
            case .accountLockedOut:
                return String(localized: "The account is locked out.")
            case .accountRestriction:
                return String(localized: "Account restrictions prevent this logon.")
            case .accessDenied, .insufficientPrivileges, .logonTypeNotGranted:
                return String(localized: "Access was denied. The account may not be allowed to log on remotely to \(hostname).")
            case .clientRevoked:
                return String(localized: "The client credentials have been revoked.")
            case .kdcUnreachable:
                return String(localized: "The Kerberos server (KDC) could not be reached.")
            case .ntlmBlocked:
                return String(localized: "\(hostname) does not accept NTLM authentication.")
            case .targetBooting:
                return String(localized: "\(hostname) is still starting up. Try again in a moment.")
            case .activationTimeout:
                return String(localized: "\(hostname) did not finish setting up the session in time.")
            case .connectCancelled:
                return String(localized: "The connection was cancelled.")
            case .preConnectFailed, .connectUndefined, .postConnectFailed, .mcsConnectInitialError:
                break
            }
        }

        if let freeRDPDescription, !freeRDPDescription.isEmpty {
            return String(localized: "Could not connect to \(endpoint): \(freeRDPDescription)")
        }
        return String(localized: "Could not connect to \(endpoint).")
    }
}
