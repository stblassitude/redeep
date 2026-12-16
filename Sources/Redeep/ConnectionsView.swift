import SwiftUI
import AppKit

/// The Connections window: a list of saved connections.
struct ConnectionsView: View {
    @EnvironmentObject var store: ConnectionsStore
    @Environment(\.openWindow) private var openWindow

    @State private var selection: UUID?
    @State private var isAdding = false
    @State private var editingConnection: SavedConnection?
    /// The stored password of `editingConnection`, read from the keychain
    /// once when the edit sheet opens.
    @State private var editingPassword = ""
    /// Set when the keychain refused a password.
    @State private var keychainError: String?
    @State private var pendingDelete: SavedConnection?
    @State private var showDeleteAlert = false
    @State private var lastTap: (id: UUID, date: Date)?

    private var selectedConnection: SavedConnection? {
        guard let selection else { return nil }
        return store.connections.first { $0.id == selection }
    }

    /// The system double-click interval — the window within which two taps on
    /// the same row count as a double-click.
    private var doubleClickInterval: TimeInterval {
        NSEvent.doubleClickInterval
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if store.connections.isEmpty {
                emptyState
            } else {
                connectionsList
            }
            Divider()
            actionBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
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
        .alert("Delete connection?", isPresented: $showDeleteAlert) {
            Button("Delete", role: .destructive) {
                if let pendingDelete {
                    store.remove(id: pendingDelete.id)
                    if selection == pendingDelete.id { selection = nil }
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        } message: {
            Text(pendingDelete.map { String(localized: "Remove “\($0.displayName)” from your list?") } ?? "")
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack {
            Label("Connections", systemImage: "network")
                .font(.system(size: 17, weight: .semibold, design: .rounded))

            Spacer()

            Button("Add") {
                isAdding = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "network")
                .font(.system(size: 56))
                .foregroundStyle(.tint)

            Text("No connections yet")
                .font(.system(size: 20, weight: .semibold))

            Text("Add a connection to connect to an RDP desktop.")
                .foregroundStyle(.secondary)

            Button("Add Connection") {
                isAdding = true
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(36)
    }

    // MARK: - List

    private var connectionsList: some View {
        // A plain scrollable list rather than a List: the List's built-in
        // selection gesture competes with row gestures, so a double-tap on a
        // row never fires. Manual selection + a single row gesture is reliable.
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(store.connections) { connection in
                    connectionRow(connection)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(selection == connection.id ? Color.accentColor.opacity(0.18) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            handleRowTap(connection)
                        }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func connectionRow(_ connection: SavedConnection) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 22))
                .foregroundStyle(.tint)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(connection.displayName)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                Text(connection.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 6)
    }

    // MARK: - Action bar

    private var actionBar: some View {
        HStack(spacing: 10) {
            if let selected = selectedConnection {
                Button("Connect") {
                    connect(selected)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Edit") {
                    editingPassword = PasswordStore.password(for: selected.id) ?? ""
                    editingConnection = selected
                }
                .buttonStyle(.bordered)

                Button("Delete") {
                    pendingDelete = selected
                    showDeleteAlert = true
                }
                .buttonStyle(.bordered)
            } else {
                Text("Select a connection")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Actions

    /// Detects a double-tap manually: two taps on the same row within the
    /// system double-click interval. Works regardless of whether the row is
    /// already selected.
    private func handleRowTap(_ connection: SavedConnection) {
        let now = Date()
        if let last = lastTap, last.id == connection.id, now.timeIntervalSince(last.date) < doubleClickInterval {
            lastTap = nil
            selection = connection.id
            connect(connection)
        } else {
            lastTap = (connection.id, now)
            selection = connection.id
        }
    }

    private func connect(_ connection: SavedConnection) {
        // Raise the Connections window (if needed) first, then open the session
        // window so it lands on top with focus. If a session window is already
        // open for this connection, openWindow brings that window to the front
        // instead of opening a new one.
        openWindow(id: "connections")
        openWindow(id: "session", value: SessionRequest(connection: connection))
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
