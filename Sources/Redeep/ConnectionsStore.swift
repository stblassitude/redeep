import Foundation

/// The list of saved connections, persisted in the app's preferences.
///
/// Stored as JSON in `UserDefaults` under a single key. All mutations go
/// through the methods below, which keep the in-memory list and the
/// persisted copy in sync.
@MainActor
final class ConnectionsStore: ObservableObject {
    @Published private(set) var connections: [SavedConnection] = []

    private static let storageKey = "redeep.savedConnections"

    init() {
        connections = Self.loadFromPreferences()
    }

    // MARK: - Mutations

    func add(_ connection: SavedConnection) {
        connections.append(connection)
        persist()
    }

    func update(_ connection: SavedConnection) {
        guard let index = connections.firstIndex(where: { $0.id == connection.id }) else { return }
        connections[index] = connection
        persist()
    }

    func remove(id: UUID) {
        connections.removeAll { $0.id == id }
        persist()
    }

    func remove(atOffsets offsets: IndexSet) {
        connections.remove(atOffsets: offsets)
        persist()
    }

    // MARK: - Persistence

    private func persist() {
        do {
            let data = try JSONEncoder().encode(connections)
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        } catch {
            print("ConnectionsStore: failed to persist connections: \(error)")
        }
    }

    private static func loadFromPreferences() -> [SavedConnection] {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return [] }
        return (try? JSONDecoder().decode([SavedConnection].self, from: data)) ?? []
    }
}
