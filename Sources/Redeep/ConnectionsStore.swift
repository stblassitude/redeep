import Foundation

/// The list of saved connections, persisted in the app's preferences.
///
/// Stored as JSON in `UserDefaults` under a single key; the passwords are
/// kept in the keychain (`PasswordStore`). All mutations go through the
/// methods below, which keep the in-memory list, the persisted copy and the
/// keychain in sync.
@MainActor
final class ConnectionsStore: ObservableObject {
    @Published private(set) var connections: [SavedConnection] = []

    private static let storageKey = "redeep.savedConnections"

    init() {
        connections = Self.loadFromPreferences()
        migratePasswordsToKeychain()
    }

    // MARK: - Mutations

    /// Add a connection and store its password. Throws when the keychain
    /// refuses the password; the connection is added either way.
    func add(_ connection: SavedConnection, password: String) throws {
        connections.append(connection)
        persist()
        try PasswordStore.setPassword(password, for: connection.id, label: PasswordStore.label(for: connection))
    }

    /// Add a copy of a connection right after it, with its password, and
    /// return the copy. The copy is named like a Finder copy: "Name copy".
    /// Throws when the keychain refuses the password; the copy is added
    /// either way.
    @discardableResult
    func duplicate(id: UUID) throws -> SavedConnection? {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = connections[index]
        copy.id = UUID()
        copy.name = String(localized: "\(connections[index].displayName) copy",
                           comment: "The name of a duplicated connection, like a Finder copy")
        connections.insert(copy, at: index + 1)
        persist()
        if let password = PasswordStore.password(for: id) {
            try PasswordStore.setPassword(password, for: copy.id, label: PasswordStore.label(for: copy))
        }
        return copy
    }

    /// Update a connection and its password. Throws when the keychain
    /// refuses the password; the connection is updated either way.
    func update(_ connection: SavedConnection, password: String) throws {
        guard let index = connections.firstIndex(where: { $0.id == connection.id }) else { return }
        connections[index] = connection
        persist()
        try PasswordStore.setPassword(password, for: connection.id, label: PasswordStore.label(for: connection))
    }

    func remove(id: UUID) {
        connections.removeAll { $0.id == id }
        persist()
        deletePassword(for: id)
    }

    func remove(atOffsets offsets: IndexSet) {
        let ids = offsets.map { connections[$0].id }
        connections.remove(atOffsets: offsets)
        persist()
        ids.forEach(deletePassword(for:))
    }

    private func deletePassword(for id: UUID) {
        do {
            try PasswordStore.deletePassword(for: id)
        } catch {
            print("ConnectionsStore: failed to delete the password: \(error)")
        }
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

    /// Earlier versions kept the passwords in the preferences, in plain text.
    /// Move them to the keychain, then rewrite the preferences without them.
    /// When the keychain refuses a password, the preferences are left as they
    /// are and the next launch tries again — unless a connection is changed
    /// before that: saving the list then drops the password that did not move.
    private func migratePasswordsToKeychain() {
        struct LegacyEntry: Decodable {
            let id: UUID
            let password: String?
        }
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let entries = try? JSONDecoder().decode([LegacyEntry].self, from: data),
              entries.contains(where: { $0.password != nil }) else { return }

        var allMoved = true
        for entry in entries {
            guard let password = entry.password, !password.isEmpty,
                  let connection = connections.first(where: { $0.id == entry.id }) else { continue }
            do {
                try PasswordStore.setPassword(password, for: entry.id, label: PasswordStore.label(for: connection))
            } catch {
                print("ConnectionsStore: could not move the password of \(connection.displayName) to the keychain: \(error)")
                allMoved = false
            }
        }
        if allMoved {
            persist()
        }
    }
}
