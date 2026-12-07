import Foundation

/// Value presented by a session window. Each connect creates a fresh request
/// (with a unique ID), so every connection opens its own window.
struct SessionRequest: Codable, Hashable, Sendable {
    var connection: SavedConnection
    var requestID: UUID = UUID()
}
