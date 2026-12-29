import Foundation

/// The status of a license that ``LicenseFileContents/check(now:latestSeenAt:maximumClockSkew:)``
/// worked out from a license file.
public struct LicenseFileCheck: Sendable, Equatable {
    /// `true` when the application can use the license. The application must use this value to
    /// allow or refuse access.
    public let valid: Bool

    /// The status of the license at the time of the check. The status is ``LicenseStatus/active``,
    /// ``LicenseStatus/grace`` or ``LicenseStatus/expired``, because Seatify issues no file for a
    /// suspended license.
    public let status: LicenseStatus

    /// `true` when the expiry date and the grace period have passed. An expired license is still
    /// valid when the policy uses Keep access or Perpetual fallback.
    public let expired: Bool

    /// ``LicenseReason/expired`` when ``valid`` is `false`. It is `nil` when ``valid`` is `true`.
    public let reason: LicenseReason?

    /// The latest time that the application has read. Store it, and pass it to the next check.
    public let latestSeenAt: Date
}
