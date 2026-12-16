import SwiftUI
import RedeepCore

/// The connection form: name, then the connection, authentication and
/// display sections.
///
/// Used in the add/edit sheet of the Connections window. Produces a
/// `SavedConnection` and its password on save — the caller decides whether
/// to add or update, and stores the password in the keychain.
struct ConnectionFormView: View {
    /// The connection to edit, or an empty one for a new entry.
    let initial: SavedConnection
    let onSave: (SavedConnection, String) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var hostname: String
    @State private var port: String
    @State private var username: String
    @State private var password: String
    @State private var domain: String
    @State private var desktopWidth: String
    @State private var desktopHeight: String
    @State private var acceptAllCerts: Bool
    @State private var adminSession: Bool

    @State private var resolution: Resolution

    @State private var errorMessage: String?

    @FocusState private var focusedField: Field?
    @Environment(\.openWindow) private var openWindow

    init(
        initial: SavedConnection,
        initialPassword: String = "",
        onSave: @escaping (SavedConnection, String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initial = initial
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: initial.name)
        _hostname = State(initialValue: initial.hostname)
        _port = State(initialValue: String(initial.port))
        _username = State(initialValue: initial.username)
        _password = State(initialValue: initialPassword)
        _domain = State(initialValue: initial.domain)
        _desktopWidth = State(initialValue: String(initial.desktopWidth))
        _desktopHeight = State(initialValue: String(initial.desktopHeight))
        _acceptAllCerts = State(initialValue: initial.acceptAllCertificates)
        _adminSession = State(initialValue: initial.adminSession)
        _resolution = State(initialValue: Resolution(width: initial.desktopWidth, height: initial.desktopHeight))
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(initial.hostname.isEmpty ? LocalizedStringKey("Add Connection") : LocalizedStringKey("Edit Connection"))
                .font(.system(size: 20, weight: .bold, design: .rounded))

            HStack {
                Text("Name")
                    .frame(width: Self.labelWidth, alignment: .leading)
                    .foregroundStyle(.secondary)
                TextField("Office PC (optional)", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            GroupBox("Connection") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Host")
                            .frame(width: Self.labelWidth, alignment: .leading)
                            .foregroundStyle(.secondary)
                        TextField("192.168.1.10", text: $hostname)
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .hostname)
                    }
                    fieldRow("Port", text: $port, placeholder: "3389", focus: .port)
                }
            }

            GroupBox("Authentication") {
                VStack(alignment: .leading, spacing: 10) {
                    fieldRow("Username", text: $username, placeholder: "Administrator", focus: .username)
                    fieldRow("Password", text: $password, placeholder: "••••••", secure: true, focus: .password)
                    fieldRow("Domain", text: $domain, placeholder: "WORKGROUP", focus: .domain)
                    // Wraps rather than truncating, should the label not fit
                    // (larger text, another font).
                    Toggle(isOn: $acceptAllCerts) {
                        Text("Automatically accept any server certificate (insecure)")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                    .help("Connects without checking the host's certificate, and stores it as trusted. Anyone who can intercept the connection can then pose as the host. When off, you are asked to verify certificates that cannot be checked automatically.")
                }
            }

            GroupBox("Display") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Resolution")
                            .frame(width: Self.labelWidth, alignment: .leading)
                            .foregroundStyle(.secondary)
                        Picker(selection: $resolution) {
                            ForEach(Resolution.presets, id: \.self) { preset in
                                Text(verbatim: preset.label).tag(preset)
                            }
                            Divider()
                            Text("Custom").tag(Resolution.custom)
                        } label: {
                            EmptyView()
                        }
                        .labelsHidden()
                        .fixedSize()
                        Spacer()
                    }
                    if resolution == .custom {
                        HStack {
                            fieldRow("Width", text: $desktopWidth, placeholder: "1280", focus: .width)
                            fieldRow("Height", text: $desktopHeight, placeholder: "720", focus: .height)
                        }
                    }
                    Toggle(isOn: $adminSession) {
                        Text("Connect to admin session (/admin)")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                    .help("Requests the console session, like mstsc /admin. On Windows Server 2008 and later this is an administrative session that needs no RDS licence, not the physical console.")
                }
            }
            .onChange(of: resolution) { _, newValue in
                // A preset fills in its size, so Custom starts from the
                // last one chosen.
                if case .preset(let width, let height) = newValue {
                    desktopWidth = String(width)
                    desktopHeight = String(height)
                }
            }
            .onChange(of: focusedField) { oldValue, _ in
                // Once the custom size is entered, show a standard one as
                // its menu item. Not while typing: "800" could be on its
                // way to "8000", and the fields would vanish under the
                // cursor.
                if oldValue == .width || oldValue == .height {
                    snapCustomSizeToPreset()
                }
            }

            if let error = errorMessage {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            HStack {
                // The standard help button, lower left: opens the help topic
                // on these settings.
                HelpLink {
                    HelpController.shared.show(.connectionSettings, openWindow: openWindow)
                }
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Button("Save") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 480)
        .onAppear {
            // Focus the hostname field so the user can type immediately.
            focusedField = .hostname
        }
    }

    private func save() {
        let trimmedHostname = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHostname.isEmpty else {
            errorMessage = String(localized: "Please enter a hostname.")
            return
        }

        let portValue = clampedInt(port, defaultValue: 3389, minimum: 1, maximum: 65535)
        let widthValue = clampedInt(desktopWidth, defaultValue: 1280, minimum: 16, maximum: 16384)
        let heightValue = clampedInt(desktopHeight, defaultValue: 720, minimum: 16, maximum: 16384)

        let connection = SavedConnection(
            id: initial.id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            hostname: trimmedHostname,
            port: portValue,
            username: username,
            domain: domain,
            desktopWidth: widthValue,
            desktopHeight: heightValue,
            acceptAllCertificates: acceptAllCerts,
            adminSession: adminSession
        )
        onSave(connection, password)
    }

    /// Selects the menu item of a standard size typed into the custom fields.
    private func snapCustomSizeToPreset() {
        guard resolution == .custom,
              let width = Int(desktopWidth.trimmingCharacters(in: .whitespaces)),
              let height = Int(desktopHeight.trimmingCharacters(in: .whitespaces))
        else { return }
        let match = Resolution(width: width, height: height)
        if match != .custom {
            resolution = match
        }
    }

    private func clampedInt(_ value: String, defaultValue: Int, minimum: Int, maximum: Int) -> Int {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int(trimmed) else { return defaultValue }
        return min(max(parsed, minimum), maximum)
    }

    /// Wide enough for the labels in all languages ("Nombre de usuario").
    private static let labelWidth: CGFloat = 120

    /// A labeled text field. The placeholder is an example value, not translated.
    private func fieldRow(_ label: LocalizedStringKey, text: Binding<String>, placeholder: String, secure: Bool = false, focus: Field) -> some View {
        HStack {
            Text(label)
                .frame(width: Self.labelWidth, alignment: .leading)
                .foregroundStyle(.secondary)
            if secure {
                SecureField(text: text) { Text(verbatim: placeholder) }
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: focus)
            } else {
                TextField(text: text) { Text(verbatim: placeholder) }
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: focus)
            }
        }
    }
}

/// The fields the form moves focus between.
private enum Field: Hashable {
    case hostname, port, username, password, domain, width, height
}

/// An entry of the resolution menu: a standard size, or a custom one
/// entered in the width and height fields.
enum Resolution: Hashable {
    case preset(width: Int, height: Int)
    case custom

    static let presets: [Resolution] = [
        .preset(width: 800, height: 600),
        .preset(width: 1024, height: 768),
        .preset(width: 1280, height: 720),
        .preset(width: 1920, height: 1080),
    ]

    /// The preset of this size, or `.custom` for any other.
    init(width: Int, height: Int) {
        let preset = Resolution.preset(width: width, height: height)
        self = Self.presets.contains(preset) ? preset : .custom
    }

    /// The menu item's title, e.g. "1280 × 720". Not translated.
    var label: String {
        switch self {
        case .preset(let width, let height): "\(width) × \(height)"
        case .custom: ""
        }
    }
}
