import Foundation

/// The answer of ``LicenseClient/release(licenseKey:device:)``.
public struct LicenseRelease: Sendable, Equatable {
    /// `true` when Seatify removed the binding of the device.
    public let released: Bool

    /// The cause when ``released`` is `false`. It is `nil` when ``released`` is `true`.
    ///
    /// After ``LicenseReason/notClaimed``, the device holds no device slot. The application can
    /// remove the stored license key, as after a successful release.
    public let reason: LicenseReason?

    /// The date that the License API signed the answer. You can store it as the latest time that
    /// the application has seen.
    public let signedAt: Date
}

struct LicenseReleaseBody: Decodable {
    let released: Bool
    let reason: LicenseReason?
}
