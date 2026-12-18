import Foundation

/// The answer of ``LicenseClient/exitProcess(licenseKey:processID:device:)``.
public struct ProcessExit: Sendable, Equatable {
    /// `true` when Seatify removed the process.
    public let exited: Bool

    /// The cause when ``exited`` is `false`. It is `nil` when ``exited`` is `true`.
    ///
    /// After ``LicenseReason/notClaimed`` or ``LicenseReason/processNotSpawned``, the process holds
    /// no process slot. The application does not need to report the exit again.
    public let reason: LicenseReason?

    /// The date that the License API signed the answer. You can store it as the latest time that
    /// the application has seen.
    public let signedAt: Date
}

struct ProcessExitBody: Decodable {
    let exited: Bool
    let reason: LicenseReason?
}
