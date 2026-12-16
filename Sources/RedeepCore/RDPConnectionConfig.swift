import Foundation

/// Connection settings for a Redeep session.
///
/// This is a plain value type that is translated into the C shim's
/// `redeep_config_t` by `RDPSession`.
public struct RDPConnectionConfig: Sendable, Equatable {
    /// RDP server hostname or IP.
    public var hostname: String
    /// RDP server port (default 3389).
    public var port: UInt16
    /// Logon username (optional).
    public var username: String
    /// Logon password (optional).
    public var password: String
    /// Logon domain (optional).
    public var domain: String
    /// Requested desktop width in pixels.
    public var desktopWidth: UInt32
    /// Requested desktop height in pixels.
    public var desktopHeight: UInt32
    /// Color depth in bits per pixel (32, 24 or 16).
    public var colorDepth: UInt32
    /// Automatically log in when username/password are provided.
    public var autoLogon: Bool
    /// Grab the local mouse cursor while connected.
    public var grabMouse: Bool
    /// Use software GDI rendering (recommended; avoids GPU-specific issues).
    public var softwareGdi: Bool
    /// Accept any server certificate without prompting.
    public var acceptAllCertificates: Bool
    /// Present in fullscreen mode.
    public var fullscreen: Bool
    /// Request the console/admin session (`mstsc /admin`).
    public var adminSession: Bool
    /// Directory for FreeRDP's data: stored server certificates and licenses.
    /// nil uses FreeRDP's default (~/.config/freerdp).
    public var configPath: String?

    public init(
        hostname: String,
        port: UInt16 = 3389,
        username: String = "",
        password: String = "",
        domain: String = "",
        desktopWidth: UInt32 = 1280,
        desktopHeight: UInt32 = 800,
        colorDepth: UInt32 = 32,
        autoLogon: Bool = true,
        grabMouse: Bool = true,
        softwareGdi: Bool = true,
        acceptAllCertificates: Bool = false,
        fullscreen: Bool = false,
        adminSession: Bool = false,
        configPath: String? = nil
    ) {
        self.hostname = hostname
        self.port = port
        self.username = username
        self.password = password
        self.domain = domain
        self.desktopWidth = desktopWidth
        self.desktopHeight = desktopHeight
        self.colorDepth = colorDepth
        self.autoLogon = autoLogon
        self.grabMouse = grabMouse
        self.softwareGdi = softwareGdi
        self.acceptAllCertificates = acceptAllCertificates
        self.fullscreen = fullscreen
        self.adminSession = adminSession
        self.configPath = configPath
    }

    /// A copy with the password cleared — used for logging/diagnostics.
    public var safeForLogging: RDPConnectionConfig {
        var copy = self
        copy.password = ""
        return copy
    }
}

/// Connection state reported by the session.
public enum RDPConnectionState: String, Sendable, Equatable {
    case connecting
    case authenticating
    case connected
    case disconnected
    case failed
}
