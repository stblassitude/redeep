import Foundation
import RedeepCore

/// A user-configured connection, persisted in the app's preferences.
///
/// This is the app-level counterpart of `RDPConnectionConfig` (the runtime
/// configuration used to start a session). It carries no session state.
struct SavedConnection: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var hostname: String
    var port: Int
    var username: String
    var password: String
    var domain: String
    var desktopWidth: Int
    var desktopHeight: Int
    var acceptAllCertificates: Bool

    init(
        id: UUID = UUID(),
        hostname: String,
        port: Int = 3389,
        username: String = "",
        password: String = "",
        domain: String = "",
        desktopWidth: Int = 1280,
        desktopHeight: Int = 800,
        acceptAllCertificates: Bool = true
    ) {
        self.id = id
        self.hostname = hostname
        self.port = port
        self.username = username
        self.password = password
        self.domain = domain
        self.desktopWidth = desktopWidth
        self.desktopHeight = desktopHeight
        self.acceptAllCertificates = acceptAllCertificates
    }

    /// The runtime configuration used to start a session.
    var config: RDPConnectionConfig {
        RDPConnectionConfig(
            hostname: hostname,
            port: UInt16(clamping: port),
            username: username,
            password: password,
            domain: domain,
            desktopWidth: UInt32(clamping: desktopWidth),
            desktopHeight: UInt32(clamping: desktopHeight),
            acceptAllCertificates: acceptAllCertificates
        )
    }

    /// Short display label, e.g. "192.168.1.10:3389".
    var displayName: String {
        "\(hostname):\(port)"
    }

    /// Secondary line under the name in the list, e.g. "user@WORKGROUP · 1280×800".
    var subtitle: String {
        var parts: [String] = []
        let credentials = username.isEmpty ? "" : (domain.isEmpty ? username : "\(username)@\(domain)")
        if !credentials.isEmpty {
            parts.append(credentials)
        }
        parts.append("\(desktopWidth)×\(desktopHeight)")
        return parts.joined(separator: " · ")
    }
}
