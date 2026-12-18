/// The algorithm of the license files of a policy.
///
/// The application knows the algorithm of its license files from the policy. A file that names
/// another algorithm is not valid, because a file must never choose its own algorithm.
public enum LicenseFileAlgorithm: String, Sendable {
    /// The policy encrypts license files. The algorithm is `aes-256-gcm+ed25519`.
    case encrypted = "aes-256-gcm+ed25519"

    /// The policy does not encrypt license files. The algorithm is `base64+ed25519`.
    case plain = "base64+ed25519"
}
