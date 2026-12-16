import SwiftUI
import AppKit
import RedeepCore

/// The content of the Software Update window, following the update
/// controller's phase.
struct UpdateView: View {
    @ObservedObject var controller: UpdateController

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(width: 600)
    }

    @ViewBuilder
    private var content: some View {
        switch controller.phase {
        case .idle, .checking:
            Text("Checking for updates…").font(.headline)
            ProgressView().progressViewStyle(.linear)
            buttons { Button("Cancel") { controller.closeWindow() } }

        case .upToDate(let latest):
            Text("Redeep is up to date.").font(.headline)
            Text("You are running version \(controller.currentVersion?.description ?? "?"); the latest release is \(latest.description).")
                .fixedSize(horizontal: false, vertical: true)
            buttons {
                Button("OK") { controller.closeWindow() }
                    .keyboardShortcut(.defaultAction)
            }

        case .available(let release, let version):
            Text("A new version of Redeep is available.").font(.headline)
            Text("Redeep \(version.description) is available — you have \(controller.currentVersion?.description ?? "?"). Installing it quits Redeep, which disconnects any open sessions, and relaunches the new version.")
                .fixedSize(horizontal: false, vertical: true)
            ReleaseNotes(markdown: release.body)
            buttons {
                Button("Skip This Version") { controller.skip(version) }
                Spacer()
                Button("Release Page") { controller.openReleasePage(release) }
                Button("Later") { controller.closeWindow() }
                    .keyboardShortcut(.cancelAction)
                Button("Download and Install") { controller.downloadAndInstall(release, version: version) }
                    .keyboardShortcut(.defaultAction)
            }

        case .developmentBuild(let release):
            Text("This is a development build.").font(.headline)
            Text("The latest release is \(release.version?.description ?? release.tagName). A development build cannot update itself; download the release from GitHub instead.")
                .fixedSize(horizontal: false, vertical: true)
            buttons {
                Button("Close") { controller.closeWindow() }
                    .keyboardShortcut(.cancelAction)
                Button("Open Release Page") { controller.openReleasePage(release) }
                    .keyboardShortcut(.defaultAction)
            }

        case .downloading(let fraction):
            Text("Downloading update…").font(.headline)
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            buttons { Button("Cancel") { controller.closeWindow() } }

        case .installing:
            Text("Installing update…").font(.headline)
            Text("Verifying the download. Redeep will relaunch when the update is installed.")
                .fixedSize(horizontal: false, vertical: true)
            ProgressView().progressViewStyle(.linear)

        case .manualInstall(let location):
            Text("The update is ready to install.").font(.headline)
            Text("Redeep cannot replace itself at its current location. The verified new version was saved as “\(location.lastPathComponent)” in \(location.deletingLastPathComponent().lastPathComponent): quit Redeep and move it to your Applications folder.")
                .fixedSize(horizontal: false, vertical: true)
            buttons {
                Button("Close") { controller.closeWindow() }
                    .keyboardShortcut(.cancelAction)
                Button("Show in Finder") { controller.revealInFinder(location) }
                    .keyboardShortcut(.defaultAction)
            }

        case .failed(let message):
            Text("The update did not succeed.").font(.headline)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            buttons {
                Button("Release Page") { controller.openReleasePage(nil) }
                Button("Try Again") { controller.checkForUpdates() }
                Button("OK") { controller.closeWindow() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Spacer()
            Group { content() }
                .fixedSize()
        }
        .padding(.top, 4)
    }
}

/// A release's notes (GitHub Markdown) in a scrolling box. Headings are shown
/// in bold; inline Markdown (links, emphasis, code) is rendered.
private struct ReleaseNotes: View {
    let markdown: String?

    var body: some View {
        if let lines, !lines.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
                .textSelection(.enabled)
            }
            .frame(height: 160)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        }
    }

    private var lines: [AttributedString]? {
        guard let markdown else { return nil }
        return markdown
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { line in
                var text = line
                var isHeading = false
                if text.hasPrefix("#") {
                    text = String(text.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
                    isHeading = true
                } else if text.hasPrefix("- ") || text.hasPrefix("* ") {
                    text = "• " + text.dropFirst(2)
                }
                var attributed = (try? AttributedString(
                    markdown: text,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                )) ?? AttributedString(text)
                if isHeading {
                    attributed.font = .body.bold()
                }
                return attributed
            }
    }
}
