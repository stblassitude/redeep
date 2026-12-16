import SwiftUI
import AppKit
import RedeepCore

/// Links and identifiers shown in the About window.
enum AboutLinks {
    static let repository = URL(string: "https://github.com/stblassitude/redeep")!
    static let freeRDP = URL(string: "https://www.freerdp.com/")!
    static let freeRDPRepository = URL(string: "https://github.com/FreeRDP/FreeRDP")!
    static let license = URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!
}

/// The content of the About Redeep window: app icon, name and version, a link
/// to the GitHub repository, and a note that the RDP protocol is provided by
/// FreeRDP (with the linked FreeRDP version).
struct AboutView: View {
    private let appVersion = AboutView.bundleVersion()
    private let freeRDPVersion = FreeRDPInfo.version
    private let freeRDPRevision = FreeRDPInfo.buildRevision

    var body: some View {
        VStack(spacing: 14) {
            appIcon
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text("Redeep")
                    .font(.title.bold())
                Text(appVersion)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Text("A native macOS client for the Remote Desktop Protocol.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Link("github.com/stblassitude/redeep", destination: AboutLinks.repository)
                .focusEffectDisabled()

            Divider()

            VStack(spacing: 6) {
                Text("Redeep is built on [FreeRDP](\(AboutLinks.freeRDP.absoluteString)), the free implementation of the Remote Desktop Protocol. FreeRDP handles the connection, security, graphics decoding and virtual channels; Redeep provides the macOS user interface.")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(freeRDPVersionLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                Link("FreeRDP on GitHub", destination: AboutLinks.freeRDPRepository)
                    .font(.callout)
                    .focusEffectDisabled()
            }

            Divider()

            Text("Redeep is released under the [Apache License 2.0](\(AboutLinks.license.absoluteString)), the same license as FreeRDP. FreeRDP and WinPR are © their respective authors.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 380)
    }

    /// The bundle's app icon; a binary run via `swift run` has no icon of its
    /// own (AppKit would show a generic folder), so it gets a symbol instead.
    @ViewBuilder
    private var appIcon: some View {
        if Bundle.main.infoDictionary?["CFBundleIconFile"] != nil {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
        } else {
            Image(systemName: "display")
                .resizable()
                .scaledToFit()
                .padding(12)
                .foregroundStyle(.secondary)
        }
    }

    private var freeRDPVersionLine: String {
        if let revision = freeRDPRevision {
            return "FreeRDP \(freeRDPVersion) (\(revision))"
        }
        return "FreeRDP \(freeRDPVersion)"
    }

    /// "Version x.y.z" from the app bundle; a binary run via `swift run` has
    /// no bundle Info.plist and is reported as a development build.
    private static func bundleVersion() -> String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else {
            return String(localized: "Development build")
        }
        if let build = info?["CFBundleVersion"] as? String, build != short {
            return String(localized: "Version \(short) (\(build))")
        }
        return String(localized: "Version \(short)")
    }
}
