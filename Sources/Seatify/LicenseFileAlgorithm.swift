/// The algorithm of the license files of a policy.
///
/// The policy sets the algorithm of the license files. Use the same algorithm in the application.
/// A file that names another algorithm is not valid, because the algorithm must never come from
/// the file.
public enum LicenseFileAlgorithm: String, Sendable {
    /// The policy encrypts license files. The algorithm is `aes-256-gcm+ed25519`.
    case encrypted = "aes-256-gcm+ed25519"

    /// The policy does not encrypt license files. The algorithm is `base64+ed25519`.
    case plain = "base64+ed25519"
}
