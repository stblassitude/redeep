import Foundation

/// A release version such as "0.9.3" or "v1.2.0-beta1", ordered numerically.
///
/// The numeric components are compared one by one (missing components count
/// as 0, so "1.2" == "1.2.0"). A version with a pre-release suffix ("-beta1")
/// sorts before the same version without one; two suffixes compare as text.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let components: [Int]
    public let preRelease: String?

    /// Parses a version string; a leading "v" (as in Git tags) is ignored.
    /// Returns nil when the string does not start with a number.
    public init?(_ string: String) {
        var text = Substring(string.trimmingCharacters(in: .whitespaces))
        if text.first == "v" || text.first == "V" {
            text = text.dropFirst()
        }
        let parts = text.split(separator: "-", maxSplits: 1)
        guard let core = parts.first, !core.isEmpty else { return nil }
        var numbers: [Int] = []
        for piece in core.split(separator: ".", omittingEmptySubsequences: false) {
            guard let number = Int(piece), number >= 0 else { return nil }
            numbers.append(number)
        }
        components = numbers
        preRelease = parts.count > 1 ? String(parts[1]) : nil
    }

    public var description: String {
        let core = components.map(String.init).joined(separator: ".")
        return preRelease.map { "\(core)-\($0)" } ?? core
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        compareComponents(lhs, rhs) == .orderedSame && lhs.preRelease == rhs.preRelease
    }

    public func hash(into hasher: inout Hasher) {
        var trimmed = components
        while trimmed.last == 0 { trimmed.removeLast() }
        hasher.combine(trimmed)
        hasher.combine(preRelease)
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        switch compareComponents(lhs, rhs) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame:
            switch (lhs.preRelease, rhs.preRelease) {
            case (nil, nil), (nil, _): return false
            case (_, nil): return true
            case let (l?, r?): return l.compare(r, options: .numeric) == .orderedAscending
            }
        }
    }

    private static func compareComponents(_ lhs: AppVersion, _ rhs: AppVersion) -> ComparisonResult {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let l = index < lhs.components.count ? lhs.components[index] : 0
            let r = index < rhs.components.count ? rhs.components[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
