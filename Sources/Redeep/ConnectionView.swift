import SwiftUI
import RedeepCore

/// Connection form: hostname, port, credentials, display options.
struct ConnectionView: View {
    @ObservedObject var viewModel: ContentViewModel

    @State private var hostname: String = ""
    @State private var port: String = "3389"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var domain: String = ""
    @State private var desktopWidth: String = "1280"
    @State private var desktopHeight: String = "800"
    @State private var acceptAllCerts = true

    @FocusState private var hostnameFocused: Bool

    var body: some View {
        let isConnecting = viewModel.phase == .connecting

        return VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 14) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)

                Text("Redeep")
                    .font(.system(size: 40, weight: .bold, design: .rounded))

                Text("A native macOS RDP client")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)

                Divider()
                    .padding(.vertical, 6)

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Host")
                                .frame(width: 80, alignment: .leading)
                                .foregroundStyle(.secondary)
                            TextField("192.168.1.10", text: $hostname)
                                .textFieldStyle(.roundedBorder)
                                .focused($hostnameFocused)
                        }
                        fieldRow("Port", text: $port, placeholder: "3389")
                        Divider()
                        fieldRow("Username", text: $username, placeholder: "Administrator")
                        fieldRow("Password", text: $password, placeholder: "••••••", secure: true)
                        fieldRow("Domain", text: $domain, placeholder: "WORKGROUP")
                    }
                }
                .disabled(isConnecting)

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            fieldRow("Width", text: $desktopWidth, placeholder: "1280")
                            fieldRow("Height", text: $desktopHeight, placeholder: "800")
                        }
                        Toggle("Accept server certificates", isOn: $acceptAllCerts)
                            .toggleStyle(.checkbox)
                    }
                }
                .disabled(isConnecting)

                if let error = viewModel.errorMessage {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }

                HStack {
                    Spacer()
                    if isConnecting {
                        // Visible feedback while the connection is in flight —
                        // without this the click appears to do nothing.
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Connecting…")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.secondary)

                            Button("Cancel") {
                                viewModel.disconnect()
                            }
                            .buttonStyle(.bordered)
                            .frame(minWidth: 90, minHeight: 36)
                        }
                        .frame(minWidth: 160, minHeight: 36)
                    } else {
                        Button {
                            viewModel.config = RDPConnectionConfig(
                                hostname: hostname,
                                port: UInt16(port) ?? 3389,
                                username: username,
                                password: password,
                                domain: domain,
                                desktopWidth: UInt32(desktopWidth) ?? 1280,
                                desktopHeight: UInt32(desktopHeight) ?? 800,
                                acceptAllCertificates: acceptAllCerts
                            )
                            viewModel.connect()
                        } label: {
                            Label("Connect", systemImage: "power")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(minWidth: 160, minHeight: 36)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(hostname.isEmpty)
                    }
                    Spacer()
                }
            }
            .padding(36)
            .frame(maxWidth: 560)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            hostname = viewModel.config.hostname
            // Focus the hostname field so the user can type immediately.
            hostnameFocused = true
        }
    }

    private func fieldRow(_ label: String, text: Binding<String>, placeholder: String, secure: Bool = false) -> some View {
        HStack {
            Text(label)
                .frame(width: 80, alignment: .leading)
                .foregroundStyle(.secondary)
            if secure {
                SecureField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
            } else {
                TextField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }
}
