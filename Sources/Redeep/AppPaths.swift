import Foundation

/// Where Redeep keeps its files, following the macOS conventions.
enum AppPaths {
    /// Names the app's folders and keychain items. A fixed value rather than
    /// the bundle identifier, so that development builds (which have no
    /// bundle) use the same data as the packaged app.
    static let identifier = "com.stblassitude.redeep"

    /// FreeRDP's data — stored server certificates (server/, certs/) and
    /// licenses — in ~/Library/Application Support/com.stblassitude.redeep/FreeRDP.
    /// nil when the folder cannot be created; FreeRDP then uses its default.
    static var freeRDPDirectory: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = support
            .appendingPathComponent(identifier, isDirectory: true)
            .appendingPathComponent("FreeRDP", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        } catch {
            print("AppPaths: could not create \(directory.path): \(error)")
            return nil
        }
    }
}
