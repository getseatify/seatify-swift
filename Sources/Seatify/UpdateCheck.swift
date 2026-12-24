import Foundation

/// The answer of ``DistributionClient/checkForUpdate(version:licenseKey:device:channel:constraint:platform:arch:filetype:)``.
///
/// Decide on ``valid`` first. When ``valid`` is `true` and ``update`` is `nil`, the application
/// runs the newest version.
public struct UpdateCheck: Sendable, Equatable {
    /// The release to install.
    public struct Update: Sendable, Equatable, Decodable {
        /// The ID of the release.
        public let id: String

        /// The version to install.
        public let version: String

        /// The channel of the release.
        public let channel: ReleaseChannel

        /// The name of the release, or `nil` when the release has no name.
        public let name: String?

        /// The release notes, or `nil` when the release has none. The application can show them
        /// to the user.
        public let notes: String?

        /// The time when the release was first published.
        public let publishedAt: Date

        /// Every file of the release whose upload has finished.
        public let artifacts: [Artifact]

        /// The file for the platform, the architecture and the file type of the check. It is `nil`
        /// when no single file matches. Then choose a file from ``artifacts``.
        public let artifact: Artifact?
    }

    /// `false` when the license is refused. It is `true` when there is no update.
    public let valid: Bool

    /// The cause when ``valid`` is `false`: ``LicenseReason/productMismatch``,
    /// ``LicenseReason/suspended`` or ``LicenseReason/expired``. It is `nil` when ``valid`` is
    /// `true`.
    public let reason: LicenseReason?

    /// The version that the check sent.
    public let current: String

    /// The release to install. It is `nil` when no release has a higher version, or when
    /// ``valid`` is `false`.
    public let update: Update?

    /// The date that the Distribution API signed the answer.
    public let signedAt: Date
}

struct UpdateCheckBody: Decodable {
    let valid: Bool
    let reason: LicenseReason?
    let current: String
    let update: UpdateCheck.Update?
}
