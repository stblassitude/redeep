import CFreeRDP

/// Information about the linked FreeRDP library.
public enum FreeRDPInfo {
    /// Version of the linked FreeRDP library, e.g. "3.34.2-dev0".
    public static var version: String {
        String(cString: redeep_freerdp_version())
    }

    /// Build revision (Git commit) of the linked FreeRDP library, or nil when
    /// the library does not report one (FreeRDP reports "n/a" when built
    /// outside a Git checkout).
    public static var buildRevision: String? {
        guard let revision = redeep_freerdp_build_revision() else { return nil }
        let string = String(cString: revision)
        return string.isEmpty || string == "n/a" ? nil : string
    }
}
