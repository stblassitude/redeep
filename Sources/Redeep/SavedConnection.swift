import Foundation
import RedeepCore

/// A user-configured connection, persisted in the app's preferences.
///
/// This is the app-level counterpart of `RDPConnectionConfig` (the runtime
/// configuration used to start a session). It carries no session state, and
/// no password: that is kept in the keychain (see `PasswordStore`), so it is
/// never written to the preferences or to saved window state.
struct SavedConnection: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    /// Optional friendly name. When left empty, the hostname is used instead.
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var domain: String
    var desktopWidth: Int
    var desktopHeight: Int
    var acceptAllCertificates: Bool
    var adminSession: Bool

    init(
        id: UUID = UUID(),
        name: String = "",
        hostname: String,
        port: Int = 3389,
        username: String = "",
        domain: String = "",
        desktopWidth: Int = 1280,
        desktopHeight: Int = 800,
        acceptAllCertificates: Bool = false,
        adminSession: Bool = false
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.domain = domain
        self.desktopWidth = desktopWidth
        self.desktopHeight = desktopHeight
        self.acceptAllCertificates = acceptAllCertificates
        self.adminSession = adminSession
    }

    // Custom decoding: `name` and `adminSession` were added after the first
    // connections were saved — older entries must keep loading with defaults.
    // Older entries also have a `password`: it is ignored here, and moved to
    // the keychain by `ConnectionsStore`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        hostname = try container.decode(String.self, forKey: .hostname)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decode(String.self, forKey: .username)
        domain = try container.decode(String.self, forKey: .domain)
        desktopWidth = try container.decode(Int.self, forKey: .desktopWidth)
        desktopHeight = try container.decode(Int.self, forKey: .desktopHeight)
        acceptAllCertificates = try container.decode(Bool.self, forKey: .acceptAllCertificates)
        adminSession = try container.decodeIfPresent(Bool.self, forKey: .adminSession) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, hostname, port, username, domain, desktopWidth, desktopHeight, acceptAllCertificates, adminSession
    }

    /// The runtime configuration used to start a session, with the password
    /// from the keychain and FreeRDP's data in the app's own folder.
    func config(password: String) -> RDPConnectionConfig {
        RDPConnectionConfig(
            hostname: hostname,
            port: UInt16(clamping: port),
            username: username,
            password: password,
            domain: domain,
            desktopWidth: UInt32(clamping: desktopWidth),
            desktopHeight: UInt32(clamping: desktopHeight),
            acceptAllCertificates: acceptAllCertificates,
            adminSession: adminSession,
            configPath: AppPaths.freeRDPDirectory?.path
        )
    }

    /// The name shown for the connection: the user-provided name, or the
    /// hostname when the name is left empty.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? hostname : trimmed
    }

    /// Secondary line under the name in the list, e.g. "192.168.1.10:3389 · user@WORKGROUP · 1280×800".
    /// The hostname:port prefix is omitted when the name is empty — the
    /// hostname is already shown as the primary label in that case.
    var subtitle: String {
        var parts: [String] = []
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("\(hostname):\(port)")
        }
        let credentials = username.isEmpty ? "" : (domain.isEmpty ? username : "\(username)@\(domain)")
        if !credentials.isEmpty {
            parts.append(credentials)
        }
        parts.append("\(desktopWidth)×\(desktopHeight)")
        return parts.joined(separator: " · ")
    }
}
