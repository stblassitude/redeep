import AppKit
import CryptoKit
import Security
import SwiftUI
import RedeepCore

/// Checks GitHub for newer releases, and downloads, verifies and installs
/// them.
///
/// The check runs when the user chooses Help → Check for Updates…, and in the
/// background at launch — at most once a day. The Software Update window
/// appears for a manual check, and for an automatic check only when an update
/// is available (and the user has not skipped that version).
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(AppVersion)
        case available(GitHubRelease, AppVersion)
        /// The running binary has no version (it was not started from an app
        /// bundle): updates cannot be installed, only the release shown.
        case developmentBuild(GitHubRelease)
        case downloading(fraction: Double?)
        case installing
        /// The update was downloaded and verified but cannot replace the
        /// running app (no write access, or the app runs translocated): the
        /// new app was put at this location for the user to move.
        case manualInstall(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle

    static let repository = "stblassitude/redeep"
    static let releasesPage = URL(string: "https://github.com/\(repository)/releases")!

    private enum DefaultsKey {
        static let lastCheck = "UpdateLastCheck"
        static let skippedVersion = "UpdateSkippedVersion"
    }

    private var window: NSWindow?
    private var work: Task<Void, Never>?

    /// The running app's version, or nil for a development build.
    let currentVersion: AppVersion? = {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let string = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        else { return nil }
        return AppVersion(string)
    }()

    private init() {}

    // MARK: - Checking

    /// Called at launch: checks in the background when the previous check is
    /// at least a day old. Stays silent unless an update is available.
    func checkAutomaticallyIfDue() {
        guard currentVersion != nil else { return }
        let lastCheck = UserDefaults.standard.object(forKey: DefaultsKey.lastCheck) as? Date
        guard UpdateChecker.isAutomaticCheckDue(lastCheck: lastCheck) else { return }
        check(userInitiated: false)
    }

    /// Help → Check for Updates…
    func checkForUpdates() {
        showWindow()
        switch phase {
        case .checking, .downloading, .installing:
            return // already busy — the window shows the progress
        default:
            check(userInitiated: true)
        }
    }

    private func check(userInitiated: Bool) {
        work?.cancel()
        if userInitiated { phase = .checking }
        let checker = UpdateChecker(
            repository: Self.repository,
            currentVersion: currentVersion ?? AppVersion("0")!
        )
        let isDevelopmentBuild = currentVersion == nil
        work = Task {
            do {
                let result = try await checker.check()
                guard !Task.isCancelled else { return }
                UserDefaults.standard.set(Date(), forKey: DefaultsKey.lastCheck)
                switch result {
                case .available(let release, _) where isDevelopmentBuild:
                    phase = .developmentBuild(release)
                case .available(let release, let version):
                    let skipped = UserDefaults.standard.string(forKey: DefaultsKey.skippedVersion)
                    if !userInitiated && skipped == version.description { return }
                    phase = .available(release, version)
                    showWindow()
                case .upToDate(let latest):
                    if userInitiated { phase = .upToDate(latest) }
                }
            } catch {
                guard !Task.isCancelled, userInitiated else { return }
                phase = .failed(String(localized: "The update check failed. \(error.localizedDescription)"))
            }
        }
    }

    // MARK: - User choices

    /// Skips this version for automatic checks; a manual check still offers it.
    func skip(_ version: AppVersion) {
        UserDefaults.standard.set(version.description, forKey: DefaultsKey.skippedVersion)
        closeWindow()
    }

    func openReleasePage(_ release: GitHubRelease?) {
        NSWorkspace.shared.open(release?.htmlURL ?? Self.releasesPage)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Closes the window; cancels a running check or download.
    func closeWindow() {
        work?.cancel()
        work = nil
        phase = .idle
        window?.close()
    }

    // MARK: - Download and install

    func downloadAndInstall(_ release: GitHubRelease, version: AppVersion) {
        guard let archive = release.macOSArchive else {
            phase = .failed(String(localized: "The release \(version) has no macOS download."))
            return
        }
        guard let checksums = release.checksums else {
            phase = .failed(String(localized: "The release \(version) has no checksums, so the download cannot be verified."))
            return
        }
        work?.cancel()
        phase = .downloading(fraction: nil)
        work = Task {
            var stagingDirectory: URL?
            do {
                let staging = try Self.makeStagingDirectory()
                stagingDirectory = staging
                let archiveURL = try await Downloader.download(archive.browserDownloadURL, into: staging) { fraction in
                    Task { @MainActor in
                        let controller = UpdateController.shared
                        guard case .downloading = controller.phase else { return }
                        controller.phase = .downloading(fraction: fraction)
                    }
                }
                let (sumsData, _) = try await URLSession.shared.data(from: checksums.browserDownloadURL)
                try Task.checkCancellation()
                phase = .installing

                let newApp = try await Task.detached {
                    try Self.verifyAndExtract(
                        archive: archiveURL,
                        named: archive.name,
                        checksums: String(decoding: sumsData, as: UTF8.self),
                        expectedVersion: version,
                        into: staging
                    )
                }.value
                try Task.checkCancellation()
                try install(newApp, staging: staging)
            } catch {
                if let stagingDirectory {
                    try? FileManager.default.removeItem(at: stagingDirectory)
                }
                // A cancellation means the window was closed: nothing to show.
                if !(error is CancellationError) {
                    phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Replaces the running app with `newApp` and relaunches — or, when the
    /// app cannot be replaced in place, hands the new app to the user.
    private func install(_ newApp: URL, staging: URL) throws {
        let current = Bundle.main.bundleURL
        let parent = current.deletingLastPathComponent()
        let fileManager = FileManager.default
        let canReplace = !current.path.contains("/AppTranslocation/")
            && fileManager.isWritableFile(atPath: parent.path)
            && fileManager.isWritableFile(atPath: current.path)

        guard canReplace else {
            let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? fileManager.homeDirectoryForCurrentUser
            let destination = Self.uniqueURL(for: downloads.appendingPathComponent(newApp.lastPathComponent))
            try fileManager.moveItem(at: newApp, to: destination)
            try? fileManager.removeItem(at: staging)
            phase = .manualInstall(destination)
            revealInFinder(destination)
            return
        }

        // A detached helper waits for this process to exit, swaps the bundles
        // (restoring the old one if the swap fails) and opens the new app.
        let script = """
        pid="$1"; old="$2"; new="$3"; staging="$4"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        backup="$old.update-backup"
        rm -rf "$backup"
        if mv "$old" "$backup"; then
          if mv "$new" "$old"; then
            rm -rf "$backup"
          else
            mv "$backup" "$old"
          fi
        fi
        open "$old"
        rm -rf "$staging"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "redeep-update",
                             String(ProcessInfo.processInfo.processIdentifier),
                             current.path, newApp.path, staging.path]
        try process.run()
        NSApp.terminate(nil)
    }

    // MARK: - Verification (runs off the main actor)

    enum InstallError: LocalizedError {
        case checksumMissing(String)
        case checksumMismatch
        case extractionFailed
        case noAppInArchive
        case wrongBundle(String)
        case wrongVersion(found: String, expected: String)
        case signatureInvalid(String)

        var errorDescription: String? {
            switch self {
            case .checksumMissing(let name):
                return String(localized: "The release's checksum list does not include \(name).")
            case .checksumMismatch:
                return String(localized: "The download is damaged: its checksum does not match the release.")
            case .extractionFailed:
                return String(localized: "The downloaded archive could not be unpacked.")
            case .noAppInArchive:
                return String(localized: "The downloaded archive does not contain Redeep.app.")
            case .wrongBundle(let identifier):
                return String(localized: "The downloaded app has the wrong identifier (\(identifier)).")
            case .wrongVersion(let found, let expected):
                return String(localized: "The downloaded app is version \(found), not \(expected).")
            case .signatureInvalid(let detail):
                return String(localized: "The downloaded app's code signature is not valid. \(detail)")
            }
        }
    }

    nonisolated private static func verifyAndExtract(
        archive: URL,
        named name: String,
        checksums: String,
        expectedVersion: AppVersion,
        into staging: URL
    ) throws -> URL {
        // 1. Checksum, against the release's SHA256SUMS.
        guard let expected = UpdateChecker.parseChecksums(checksums)[name] else {
            throw InstallError.checksumMissing(name)
        }
        guard try sha256(of: archive) == expected else {
            throw InstallError.checksumMismatch
        }

        // 2. Unpack with ditto (keeps the bundle's attributes and signature).
        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, extracted.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw InstallError.extractionFailed }

        let contents = (try? FileManager.default.contentsOfDirectory(
            at: extracted, includingPropertiesForKeys: nil)) ?? []
        guard let app = contents.first(where: { $0.pathExtension == "app" }),
              let bundle = Bundle(url: app)
        else { throw InstallError.noAppInArchive }

        // 3. The same app, in the version the release promised.
        let identifier = bundle.bundleIdentifier ?? "none"
        guard identifier == Bundle.main.bundleIdentifier else {
            throw InstallError.wrongBundle(identifier)
        }
        let found = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        guard AppVersion(found) == expectedVersion else {
            throw InstallError.wrongVersion(found: found, expected: expectedVersion.description)
        }

        // 4. A valid signature; when this app is signed by a team, the update
        //    must be signed by the same team.
        try verifySignature(of: app, identifier: identifier)
        return app
    }

    nonisolated private static func verifySignature(of app: URL, identifier: String) throws {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode
        else { throw InstallError.signatureInvalid(String(localized: "The app is not signed.")) }

        var requirement: SecRequirement?
        if let team = teamIdentifier(of: Bundle.main.bundleURL) {
            let text = "anchor apple generic and identifier \"\(identifier)\" "
                + "and certificate leaf[subject.OU] = \"\(team)\""
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else {
                throw InstallError.signatureInvalid(String(localized: "The signing requirement could not be built."))
            }
        }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(staticCode, flags, requirement, &error)
        guard status == errSecSuccess else {
            let detail = error?.takeRetainedValue().localizedDescription ?? String(localized: "Status \(status).")
            throw InstallError.signatureInvalid(detail)
        }
    }

    /// The Team ID the app at `url` is signed with, or nil (ad-hoc/unsigned).
    nonisolated private static func teamIdentifier(of url: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode
        else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    nonisolated private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func makeStagingDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedeepUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func uniqueURL(for url: URL) -> URL {
        var candidate = url
        var counter = 2
        let base = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(counter)")
                .appendingPathExtension(url.pathExtension)
            counter += 1
        }
        return candidate
    }

    // MARK: - Window

    private func showWindow() {
        if window == nil {
            let hosting = NSHostingController(rootView: UpdateView(controller: self))
            hosting.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Software Update")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = WindowCloseObserver.shared
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Closing the window with its close button cancels any running work.
    @MainActor
    private final class WindowCloseObserver: NSObject, NSWindowDelegate {
        static let shared = WindowCloseObserver()
        func windowWillClose(_ notification: Notification) {
            let controller = UpdateController.shared
            if controller.phase != .installing {
                controller.work?.cancel()
                controller.work = nil
                controller.phase = .idle
            }
        }
    }
}

/// Downloads a file, reporting progress, into a directory.
private enum Downloader {
    static func download(
        _ url: URL,
        into directory: URL,
        progress: @escaping @Sendable (Double?) -> Void
    ) async throws -> URL {
        let destination = directory.appendingPathComponent(url.lastPathComponent)
        let delegate = Delegate(destination: destination, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                session.downloadTask(with: url).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    private final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let destination: URL
        let progress: @Sendable (Double?) -> Void
        var continuation: CheckedContinuation<URL, Error>?
        private var finished = false

        init(destination: URL, progress: @escaping @Sendable (Double?) -> Void) {
            self.destination = destination
            self.progress = progress
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            progress(totalBytesExpectedToWrite > 0
                     ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            // The temporary file is deleted when this method returns — move it now.
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                finish(.failure(UpdateCheckError.httpStatus(http.statusCode)))
                return
            }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                finish(.success(destination))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
            }
        }

        private func finish(_ result: Result<URL, Error>) {
            guard !finished else { return }
            finished = true
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
