import Foundation

/// Value presented by a session window.
///
/// The value is identified by the connection ID: opening the window for the
/// same connection brings the existing window to the front instead of opening
/// a new one (the full connection snapshot is kept for the session setup).
struct SessionRequest: Codable, Hashable, Sendable {
    var connection: SavedConnection

    static func == (lhs: SessionRequest, rhs: SessionRequest) -> Bool {
        lhs.connection.id == rhs.connection.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(connection.id)
    }
}
