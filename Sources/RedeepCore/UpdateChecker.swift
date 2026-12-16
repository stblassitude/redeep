import Foundation

/// A GitHub release, as returned by the GitHub REST API.
public struct GitHubRelease: Decodable, Sendable, Equatable {
    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let browserDownloadURL: URL
        public let size: Int

        public init(name: String, browserDownloadURL: URL, size: Int) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
            self.size = size
        }

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case assets
    }

    /// The release's version, parsed from its tag ("v0.9.3" → 0.9.3).
    public var version: AppVersion? { AppVersion(tagName) }

    /// The macOS app archive: `redeep-<version>-macos.zip`. A signed build is
    /// preferred over an unsigned one (`…-macos-unsigned.zip`).
    public var macOSArchive: Asset? {
        let archives = assets.filter {
            let name = $0.name.lowercased()
            return name.hasPrefix("redeep-") && name.hasSuffix(".zip") && name.contains("-macos")
        }
        return archives.first { !$0.name.lowercased().contains("unsigned") } ?? archives.first
    }

    /// The `SHA256SUMS` file published next to the archives.
    public var checksums: Asset? {
        assets.first { $0.name == "SHA256SUMS" }
    }
}

/// The result of comparing the latest release with the running version.
public enum UpdateCheckResult: Sendable, Equatable {
    /// A newer release is available.
    case available(GitHubRelease, AppVersion)
    /// The running version is the latest release (or newer).
    case upToDate(latest: AppVersion)
}

/// Errors reported by the update check.
public enum UpdateCheckError: Error, LocalizedError, Equatable {
    case httpStatus(Int)
    case noReleases
    case unparsableVersion(String)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            return "GitHub answered with HTTP status \(status)."
        case .noReleases:
            return "The project has not published any releases yet."
        case .unparsableVersion(let tag):
            return "The latest release has a tag (“\(tag)”) that is not a version number."
        }
    }
}

/// Checks GitHub for a newer release of the app.
public struct UpdateChecker: Sendable {
    /// The GitHub repository, as "owner/name".
    public let repository: String
    /// The running app's version.
    public let currentVersion: AppVersion
    private let session: URLSession

    /// How long automatic checks wait after the previous check.
    public static let automaticCheckInterval: TimeInterval = 24 * 60 * 60

    public init(repository: String, currentVersion: AppVersion, session: URLSession = .shared) {
        self.repository = repository
        self.currentVersion = currentVersion
        self.session = session
    }

    /// The API endpoint of the latest release (drafts and pre-releases are
    /// never "latest").
    public var latestReleaseURL: URL {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    /// Fetches the latest release and compares it with the current version.
    public func check() async throws -> UpdateCheckResult {
        let release = try await fetchLatestRelease()
        return try Self.evaluate(release, currentVersion: currentVersion)
    }

    /// Fetches the latest published release.
    public func fetchLatestRelease() async throws -> GitHubRelease {
        var request = URLRequest(url: latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Redeep/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw UpdateCheckError.noReleases }
            guard (200..<300).contains(http.statusCode) else {
                throw UpdateCheckError.httpStatus(http.statusCode)
            }
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    /// Compares a release with the current version.
    public static func evaluate(_ release: GitHubRelease, currentVersion: AppVersion) throws -> UpdateCheckResult {
        guard let latest = release.version else {
            throw UpdateCheckError.unparsableVersion(release.tagName)
        }
        if latest > currentVersion, !release.draft, !release.prerelease {
            return .available(release, latest)
        }
        return .upToDate(latest: latest)
    }

    /// Whether an automatic check is due: never checked, the previous check
    /// was at least `interval` ago, or the clock went backwards.
    public static func isAutomaticCheckDue(
        lastCheck: Date?,
        now: Date = Date(),
        interval: TimeInterval = automaticCheckInterval
    ) -> Bool {
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed >= interval || elapsed < 0
    }

    /// Parses a `sha256sum` listing ("<hex>  <file name>" per line; a "*"
    /// before the name marks binary mode) into lowercase digests by name.
    public static func parseChecksums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let digest = parts[0].lowercased()
            guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { continue }
            var name = parts[1].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            result[name] = digest
        }
        return result
    }
}
