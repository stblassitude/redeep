import SwiftUI

/// The Connections window: a list of saved connections.
///
/// The actions sit in the window's toolbar (Add, Edit, Connect) and in each
/// row's context menu. Double-clicking a row or pressing Return connects,
/// and the Delete key removes the selected connection.
struct ConnectionsView: View {
    @EnvironmentObject var store: ConnectionsStore
    @Environment(\.openWindow) private var openWindow

    @State private var selection: UUID?
    @State private var searchText = ""
    @State private var isAdding = false
    @State private var editingConnection: SavedConnection?
    /// The stored password of `editingConnection`, read from the keychain
    /// once when the edit sheet opens.
    @State private var editingPassword = ""
    /// Set when the keychain refused a password.
    @State private var keychainError: String?
    @State private var pendingDelete: SavedConnection?

    private var selectedConnection: SavedConnection? {
        guard let selection else { return nil }
        return connection(withID: selection)
    }

    /// The connections that match the search field: by name, host name,
    /// user name or domain.
    private var filteredConnections: [SavedConnection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.connections }
        return store.connections.filter { connection in
            [connection.displayName, connection.hostname, connection.username, connection.domain]
                .contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        content
            .frame(minWidth: 420, minHeight: 280)
            .searchable(text: $searchText, placement: .toolbar)
            .toolbar { toolbarContent }
            .sheet(isPresented: $isAdding) {
                ConnectionFormView(
                    initial: SavedConnection(hostname: ""),
                    onSave: { save($0, password: $1, isEdit: false) },
                    onCancel: { isAdding = false }
                )
            }
            .sheet(item: $editingConnection) { connection in
                ConnectionFormView(
                    initial: connection,
                    initialPassword: editingPassword,
                    onSave: { save($0, password: $1, isEdit: true) },
                    onCancel: { editingConnection = nil }
                )
            }
            .alert(
                "Password not saved",
                isPresented: Binding(get: { keychainError != nil }, set: { if !$0 { keychainError = nil } })
            ) {
                Button("OK") { keychainError = nil }
            } message: {
                Text(keychainError ?? "")
            }
            .alert(
                "Delete connection?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                presenting: pendingDelete
            ) { connection in
                Button("Delete", role: .destructive) {
                    store.remove(id: connection.id)
                    if selection == connection.id { selection = nil }
                }
                Button("Cancel", role: .cancel) {}
            } message: { connection in
                Text("Remove “\(connection.displayName)” from your list?")
            }
    }

    @ViewBuilder
    private var content: some View {
        if store.connections.isEmpty {
            emptyState
        } else if filteredConnections.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            connectionsList
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                isAdding = true
            } label: {
                Label("Add Connection", systemImage: "plus")
            }
            .help("Add a connection")
            .keyboardShortcut("n", modifiers: .command)

            Button {
                if let selectedConnection { edit(selectedConnection) }
            } label: {
                Label("Edit", systemImage: "slider.horizontal.3")
            }
            .help("Edit the selected connection")
            .keyboardShortcut("i", modifiers: .command)
            .disabled(selectedConnection == nil)

            Button {
                if let selectedConnection { connect(selectedConnection) }
            } label: {
                Label("Connect", systemImage: "play.fill")
            }
            .help("Connect to the selected computer")
            .disabled(!canConnect(selectedConnection))
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No connections yet", systemImage: "desktopcomputer")
        } description: {
            Text("Add a connection to connect to an RDP desktop.")
        } actions: {
            Button("Add Connection") {
                isAdding = true
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - List

    private var connectionsList: some View {
        List(filteredConnections, selection: $selection) { connection in
            ConnectionRow(connection: connection)
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let connection = connection(withID: id) {
                contextMenu(for: connection)
            }
        } primaryAction: { ids in
            // Double-click or Return.
            if let id = ids.first, let connection = connection(withID: id), canConnect(connection) {
                connect(connection)
            }
        }
        .onDeleteCommand {
            if let selectedConnection { pendingDelete = selectedConnection }
        }
    }

    @ViewBuilder
    private func contextMenu(for connection: SavedConnection) -> some View {
        Button("Connect") { connect(connection) }
            .disabled(!canConnect(connection))
        Button("Edit…") { edit(connection) }
        Button("Duplicate") { duplicate(connection) }
        Divider()
        Button("Delete…", role: .destructive) { pendingDelete = connection }
    }

    // MARK: - Actions

    private func connection(withID id: UUID) -> SavedConnection? {
        store.connections.first { $0.id == id }
    }

    private func canConnect(_ connection: SavedConnection?) -> Bool {
        guard let connection else { return false }
        return !connection.hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func connect(_ connection: SavedConnection) {
        // Raise the Connections window (if needed) first, then open the session
        // window so it lands on top with focus. If a session window is already
        // open for this connection, openWindow brings that window to the front
        // instead of opening a new one.
        openWindow(id: "connections")
        openWindow(id: "session", value: SessionRequest(connection: connection))
    }

    private func edit(_ connection: SavedConnection) {
        editingPassword = PasswordStore.password(for: connection.id) ?? ""
        editingConnection = connection
    }

    private func duplicate(_ connection: SavedConnection) {
        do {
            if let copy = try store.duplicate(id: connection.id) {
                selection = copy.id
            }
        } catch {
            keychainError = error.localizedDescription
        }
    }

    private func save(_ connection: SavedConnection, password: String, isEdit: Bool) {
        do {
            if isEdit {
                try store.update(connection, password: password)
            } else {
                try store.add(connection, password: password)
            }
        } catch {
            keychainError = error.localizedDescription
        }
        editingPassword = ""
        isAdding = false
        editingConnection = nil
        selection = connection.id
    }
}

/// One saved connection in the list: an icon, the name, and the details
/// underneath.
private struct ConnectionRow: View {
    let connection: SavedConnection

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "desktopcomputer")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(connection.displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(connection.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}
