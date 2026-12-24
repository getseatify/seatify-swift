import Foundation

/// A file of a release.
///
/// Download the file from ``url``. Check the downloaded file with
/// ``DistributionClient/verify(_:fileAt:)`` before the application installs it.
public struct Artifact: Sendable, Equatable, Decodable {
    /// The ID of the artifact.
    public let id: String

    /// The name of the file.
    public let filename: String

    /// The file type from the extension of the filename, such as `dmg` or `tar.gz`. It is `nil`
    /// when the filename has no extension.
    public let filetype: String?

    /// The platform of the file, or `nil` when the file has no platform.
    public let platform: Platform?

    /// The architecture of the file, or `nil` when the file has no architecture.
    public let arch: Architecture?

    /// The content type of the file.
    public let contentType: String

    /// The size of the file in bytes.
    public let size: Int64

    /// The SHA-256 of the file in lower-case hex.
    public let sha256: String

    /// The Ed25519 signature of the file in Base64.
    public let signature: String

    /// The key ID of the signing key that made ``signature``.
    public let signingKeyID: String

    /// The signature for an update framework, such as a Sparkle signature, or `nil` when the
    /// release has none. Seatify does not check this signature.
    public let vendorSignature: String?

    /// The download URL of the file. The Distribution API answers it with a redirect to a signed
    /// link. For a `licensed` product, send the license key in the `Seatify-License-Key` header.
    /// To show the device in the activity of the license, also send its fingerprint in the
    /// `Seatify-Device-Fingerprint` header.
    public let url: URL

    enum CodingKeys: String, CodingKey {
        case id, filename, filetype, platform, arch, contentType, size, sha256, signature
        case signingKeyID = "signingKeyId"
        case vendorSignature, url
    }
}
