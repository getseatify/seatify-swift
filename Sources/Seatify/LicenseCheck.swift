import Foundation

/// The answer of a claim, a validation, a heartbeat, a spawn or a process heartbeat. A trial start
/// answers a license check in ``TrialStart/check``.
///
/// Decide on ``valid``. A refused answer has `valid` set to `false` and a ``reason``. When no
/// license has the key, the answer has only ``valid``, ``expired`` and ``reason``. Every other
/// refused answer also has the status, the license, the limits and the heartbeat settings, so the
/// application can show the status of a suspended or expired license.
public struct LicenseCheck: Sendable, Equatable {
    /// A license as the License API shows it. The answer never contains the license key.
    public struct License: Sendable, Equatable, Decodable {
        /// The ID of the license.
        public let id: String

        /// The name of the license, or `nil` when the license has no name.
        public let name: String?

        /// The expiry date of the license, or `nil` when the license has no expiry date.
        public let expiresAt: Date?

        /// The time of the first claim, or `nil` when the license was never claimed.
        public let activatedAt: Date?

        /// `true` when the license is a trial license. Only
        /// ``LicenseClient/startTrial(user:device:)`` creates a trial license.
        public let trial: Bool
    }

    /// An entitlement of the license.
    public struct Entitlement: Sendable, Equatable, Decodable {
        /// The code of the entitlement. Check this value in the application.
        public let code: String

        /// The name of the entitlement.
        public let name: String

        /// Creates an entitlement, such as for a SwiftUI preview or a test of your application.
        public init(code: String, name: String) {
            self.code = code
            self.name = name
        }
    }

    /// The limits of the license, with the overrides of the license applied. A `nil` value means
    /// that there is no limit.
    public struct Limits: Sendable, Equatable, Decodable {
        /// The device limit.
        public let maxDevices: Int?

        /// The seat limit.
        public let maxSeats: Int?

        /// The limit on concurrent runs on each device.
        public let maxProcesses: Int?

        /// Creates limits, such as for a SwiftUI preview or a test of your application.
        public init(maxDevices: Int? = nil, maxSeats: Int? = nil, maxProcesses: Int? = nil) {
            self.maxDevices = maxDevices
            self.maxSeats = maxSeats
            self.maxProcesses = maxProcesses
        }
    }

    /// The binding of the device to the license.
    public struct DeviceBinding: Sendable, Equatable, Decodable {
        /// The ID of the device binding.
        public let id: String

        /// The end of the heartbeat lease, or `nil` when the policy does not require heartbeats.
        /// This is not the expiry date of the license.
        public let expiresAt: Date?
    }

    /// The heartbeat settings of the policy.
    public struct Heartbeat: Sendable, Equatable, Decodable {
        /// `true` when the policy requires heartbeats.
        public let required: Bool

        /// The number of seconds between two heartbeats, or `nil` when heartbeats are not
        /// required.
        public let intervalSeconds: Int?

        /// The extra seconds that the lease lasts after the interval, or `nil` when the policy has
        /// no heartbeat grace.
        public let graceSeconds: Int?
    }

    /// A copy of the application that runs under the license on the device.
    public struct ProcessBinding: Sendable, Equatable, Decodable {
        /// The ID of the process.
        public let id: String

        /// The process ID that the application sent.
        public let pid: String

        /// The end of the process lease. This is not the expiry date of the license.
        public let expiresAt: Date
    }

    /// The process settings of the policy.
    public struct ProcessHeartbeat: Sendable, Equatable, Decodable {
        /// `true` when Seatify counts the concurrent runs of the application.
        public let tracked: Bool

        /// The number of seconds between two process heartbeats, or `nil` when `tracked` is
        /// `false`.
        public let intervalSeconds: Int?

        /// The extra seconds that the process lease lasts after the interval, or `nil` when the
        /// policy has no process grace.
        public let graceSeconds: Int?
    }

    /// `true` when the application can use the license. The application must use this value to
    /// allow or refuse access.
    public let valid: Bool

    /// The status of the license, or `nil` when no license has the key.
    public let status: LicenseStatus?

    /// `true` when the expiry date and the grace period have passed. An expired license is still
    /// valid when the policy uses Keep access or Perpetual fallback.
    public let expired: Bool

    /// The cause when ``valid`` is `false`. It is `nil` when ``valid`` is `true`.
    public let reason: LicenseReason?

    /// The license, or `nil` when no license has the key.
    public let license: License?

    /// The entitlements of the license. The array is empty in a refused answer and in the answer
    /// to a heartbeat, a spawn or a process heartbeat. Take the entitlements from a claim or a
    /// validation.
    public let entitlements: [Entitlement]

    /// The limits of the license, or `nil` when no license has the key.
    public let limits: Limits?

    /// The binding of the device. It is `nil` when the policy does not bind devices, and in a
    /// refused answer.
    public let device: DeviceBinding?

    /// The heartbeat settings of the policy, or `nil` when no license has the key.
    public let heartbeat: Heartbeat?

    /// The process of a spawn or a process heartbeat. It is `nil` in a refused answer and in the
    /// answer to a claim, a validation or a heartbeat.
    public let process: ProcessBinding?

    /// The process settings of the policy, or `nil` when no license has the key.
    public let processHeartbeat: ProcessHeartbeat?

    /// The date that the License API signed the answer. You can store it as the latest time that
    /// the application has read.
    public let signedAt: Date
}

struct LicenseCheckBody: Decodable {
    let valid: Bool
    let status: LicenseStatus?
    let expired: Bool
    let reason: LicenseReason?
    let license: LicenseCheck.License?
    let entitlements: [LicenseCheck.Entitlement]
    let limits: LicenseCheck.Limits?
    let device: LicenseCheck.DeviceBinding?
    let heartbeat: LicenseCheck.Heartbeat?
    let process: LicenseCheck.ProcessBinding?
    let processHeartbeat: LicenseCheck.ProcessHeartbeat?
}

extension LicenseCheck.License {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        activatedAt = try container.decodeIfPresent(Date.self, forKey: .activatedAt)
        // A License API from before trials sends no `trial` field, and it has no trial licenses.
        trial = try container.decodeIfPresent(Bool.self, forKey: .trial) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case id, name, expiresAt, activatedAt, trial
    }
}

extension LicenseCheck {
    init(_ body: LicenseCheckBody, signedAt: Date) {
        valid = body.valid
        status = body.status
        expired = body.expired
        reason = body.reason
        license = body.license
        entitlements = body.entitlements
        limits = body.limits
        device = body.device
        heartbeat = body.heartbeat
        process = body.process
        processHeartbeat = body.processHeartbeat
        self.signedAt = signedAt
    }
}
