import Foundation

/// The answer of ``LicenseClient/checkOut(licenseKey:device:)``.
///
/// Decide on ``valid``. When ``valid`` is `true`, store ``licenseFile`` on the device next to the
/// license key, and replace the stored file. Open the stored file with
/// ``LicenseFile/open(_:licenseKey:signingKeys:algorithm:deviceIdentity:)`` when the License API
/// cannot be reached.
public struct LicenseCheckOut: Sendable, Equatable {
    /// `true` when Seatify issued a license file.
    public let valid: Bool

    /// The cause when ``valid`` is `false`. It is `nil` when ``valid`` is `true`.
    ///
    /// After ``LicenseReason/suspended`` or ``LicenseReason/expired``, remove the stored license
    /// file. After ``LicenseReason/notClaimed``, claim the license again and check out again.
    public let reason: LicenseReason?

    /// The license file, or `nil` when ``valid`` is `false`. The file is text that starts with
    /// the line `-----BEGIN SEATIFY LICENSE FILE-----`.
    public let licenseFile: String?

    /// The time when Seatify issued the file, or `nil` when ``valid`` is `false`.
    public let issuedAt: Date?

    /// The time when the file expires, or `nil` when ``valid`` is `false`. This is not the expiry
    /// date of the license. Check out a new file before this time.
    public let expiresAt: Date?

    /// The lifetime of the file in seconds, or `nil` when ``valid`` is `false`.
    public let ttl: Int?

    /// The date that the License API signed the answer. You can store it as the latest time that
    /// the application has seen.
    public let signedAt: Date
}

struct LicenseCheckOutBody: Decodable {
    let valid: Bool
    let reason: LicenseReason?
    let certificate: String?
    let issued: Date?
    let expiresAt: Date?
    let ttl: Int?
}
