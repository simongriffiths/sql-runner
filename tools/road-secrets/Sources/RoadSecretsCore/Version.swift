/// The version `road-secrets --version` reports. Keep `semver` in step with the spec's version.
public enum Version {
    public static let semver = "1.10.0"

    /// `road-secrets 1.9.0 (d5cb8ee, built 2026-11-28T23:20Z)`, or `(unknown commit, dev build)`
    /// when the binary was built without scripts/build-release.sh.
    public static func line(_ stamp: BuildStamp?) -> String {
        guard let stamp else { return "road-secrets \(semver) (unknown commit, dev build)" }
        return "road-secrets \(semver) (\(stamp.commit), built \(stamp.date))"
    }
}

/// Commit and build time, baked in by scripts/build-release.sh.
public struct BuildStamp: Equatable, Sendable {
    /// Short commit, with `-dirty` if the tree had uncommitted changes.
    public let commit: String
    /// UTC, as `YYYY-MM-DDTHH:MMZ`.
    public let date: String

    public init(commit: String, date: String) {
        self.commit = commit
        self.date = date
    }
}
