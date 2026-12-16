import SwiftUI
import RedeepCore

/// Asks whether to trust a server certificate FreeRDP could not verify.
///
/// Shown in the session window's status panel while the connection waits for
/// the answer. A changed certificate gets a stronger warning, shows the old
/// fingerprint next to the new one, and has no default button, so Return
/// never accepts it by accident.
struct CertificatePromptView: View {
    let certificate: RDPCertificateInfo
    let onTrustAlways: () -> Void
    let onTrustOnce: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: certificate.hasChanged
                      ? "exclamationmark.shield.fill"
                      : "lock.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(certificate.hasChanged ? .red : .orange)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(verbatim: "\(certificate.host):\(certificate.port)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Text(explanation)
                .fixedSize(horizontal: false, vertical: true)

            if certificate.nameMismatch {
                Label("The certificate was issued for a different name than “\(certificate.host)”.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            GroupBox {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    if !certificate.commonName.isEmpty {
                        detailRow("Name", certificate.commonName)
                    }
                    detailRow("Subject", certificate.subject)
                    detailRow("Issuer", certificate.issuer)
                    detailRow(certificate.previous == nil ? LocalizedStringKey("Fingerprint") : LocalizedStringKey("New fingerprint"),
                              certificate.fingerprint, monospaced: true)
                    if let previous = certificate.previous {
                        Divider().gridCellColumns(2)
                        detailRow("Old subject", previous.subject)
                        detailRow("Old issuer", previous.issuer)
                        detailRow("Old fingerprint", previous.fingerprint, monospaced: true)
                    }
                }
                .padding(4)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Trust Once", action: onTrustOnce)
                    .help("Connect this time; ask again next time.")
                if certificate.hasChanged {
                    Button("Trust Always", action: onTrustAlways)
                        .help("Replace the stored certificate and connect without asking from now on.")
                } else {
                    Button("Trust Always", action: onTrustAlways)
                        .keyboardShortcut(.defaultAction)
                        .help("Store the certificate and connect without asking from now on.")
                }
            }
        }
    }

    private var title: String {
        if certificate.hasChanged {
            return String(localized: "The certificate has changed")
        }
        if certificate.isGateway {
            return String(localized: "Verify the gateway's certificate")
        }
        return String(localized: "Verify the server's certificate")
    }

    private var explanation: String {
        if certificate.hasChanged {
            return String(localized: "The certificate presented by \(certificate.host) differs from the one you trusted before. This happens when the host's certificate is renewed, but it can also mean that someone is intercepting the connection. Only continue if you know why it changed.")
        }
        return String(localized: "Redeep cannot verify the identity of \(certificate.host): its certificate is not signed by a trusted authority. Windows hosts use such a self-signed certificate by default. Compare the fingerprint with the one shown on the host before you trust it.")
    }

    @ViewBuilder
    private func detailRow(_ label: LocalizedStringKey, _ value: String, monospaced: Bool = false) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(verbatim: value.isEmpty ? "—" : value)
                .font(monospaced ? .caption.monospaced() : .callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
