import Foundation

/// The contents of a license file that passed the checks of
/// ``LicenseFile/open(_:licenseKey:signingKeys:algorithm:deviceIdentity:)``.
///
/// The contents hold the license as it was at check-out. Call ``check(now:latestSeenAt:maximumClockSkew:)``
/// to work out the status of the license at the current time. Then use the entitlements and the
/// limits as the application uses them from a validation.
public struct LicenseFileContents: Sendable, Equatable, Decodable {
    /// The lifetime and the scope of the file.
    public struct Meta: Sendable, Equatable, Decodable {
        /// The time when Seatify issued the file.
        public let issuedAt: Date

        /// The time when the file expires. This is not the expiry date of the license.
        public let expiresAt: Date

        /// The lifetime of the file in seconds.
        public let ttl: Int

        /// The device of the file, or `nil` when the file is valid on every device of the license.
        public let scope: Scope?

        enum CodingKeys: String, CodingKey {
            case issuedAt = "issued"
            case expiresAt = "expiry"
            case ttl
            case scope
        }
    }

    /// The device that a file for one device is valid on.
    public struct Scope: Sendable, Equatable, Decodable {
        /// The SHA-256 of the fingerprint of the device, in lower-case hex.
        public let fingerprintHash: String
    }

    /// The license as it was at check-out. The file never contains the license key.
    public struct License: Sendable, Equatable, Decodable {
        /// The ID of the license.
        public let id: String

        /// The name of the license, or `nil` when the license has no name.
        public let name: String?

        /// The SHA-256 of the license key, in lower-case hex.
        public let keyHash: String

        /// The expiry date of the license, or `nil` when the license has no expiry date.
        public let expiresAt: Date?

        /// The time of the first claim, or `nil` when the license was never claimed.
        public let activatedAt: Date?

        /// The status at check-out. ``LicenseFileContents/check(now:latestSeenAt:maximumClockSkew:)``
        /// returns the status at the current time.
        public let status: LicenseStatus

        /// `true` when the license had expired at check-out.
        public let expired: Bool

        /// `true` when the license is a trial license.
        public let trial: Bool
    }

    /// The rules that define what happens after the expiry date of the license.
    public struct Expiration: Sendable, Equatable, Decodable {
        /// The After expiry rule of the policy.
        public let strategy: ExpirationStrategy

        /// The grace period after the expiry date in seconds, or `nil` when the policy has no grace
        /// period.
        public let gracePeriodSeconds: Int?
    }

    /// The lifetime and the scope of the file.
    public let meta: Meta

    /// The license as it was at check-out.
    public let license: License

    /// The limits of the license.
    public let limits: LicenseCheck.Limits

    /// The entitlements of the license.
    public let entitlements: [LicenseCheck.Entitlement]

    /// The heartbeat settings of the policy.
    public let heartbeat: LicenseCheck.Heartbeat

    /// The process settings of the policy. It is `nil` in a file from an older License API, which
    /// does not write these settings.
    public let processHeartbeat: LicenseCheck.ProcessHeartbeat?

    /// The After expiry rule and the grace period of the policy.
    public let expiration: Expiration

    /// Works out the status of the license at the current time.
    ///
    /// Store ``LicenseFileCheck/latestSeenAt`` after each check, and pass it to the next check. A
    /// clock that is set back then cannot make an old file valid again. Also store the
    /// ``LicenseCheck/signedAt`` date of each online answer when it is later.
    ///
    /// - Parameters:
    ///   - now: The time of the clock of the device.
    ///   - latestSeenAt: The latest time that the application has read, or `nil` when the
    ///     application has stored no time yet.
    ///   - maximumClockSkew: The number of seconds that `now` can be earlier than `latestSeenAt` or
    ///     the issue time of the file. The clock of a device is often a few seconds behind the
    ///     clock of Seatify.
    /// - Returns: The status of the license. Decide on ``LicenseFileCheck/valid``. An expired
    ///   license under the Expire rule is not an error.
    /// - Throws: ``SeatifyError/licenseFileExpired(expiresAt:)`` when the file has expired, and
    ///   ``SeatifyError/clockMovedBack(latestSeenAt:)`` when `now` is too early.
    public func check(now: Date = Date(), latestSeenAt: Date? = nil, maximumClockSkew: TimeInterval = 300) throws -> LicenseFileCheck {
        let earliestTime = max(latestSeenAt ?? meta.issuedAt, meta.issuedAt)
        guard now.addingTimeInterval(maximumClockSkew) >= earliestTime else {
            throw SeatifyError.clockMovedBack(latestSeenAt: earliestTime)
        }

        let time = max(now, earliestTime)
        guard time <= meta.expiresAt else {
            throw SeatifyError.licenseFileExpired(expiresAt: meta.expiresAt)
        }

        let status: LicenseStatus
        if let expiresAt = license.expiresAt, time >= expiresAt {
            if let gracePeriodSeconds = expiration.gracePeriodSeconds,
               time < expiresAt.addingTimeInterval(TimeInterval(gracePeriodSeconds)) {
                status = .grace
            } else {
                status = .expired
            }
        } else {
            status = .active
        }

        let expired = status == .expired
        let usable: Bool
        switch expiration.strategy {
        case .keepAccess, .perpetualFallback:
            usable = true
        case .expire, .unknown:
            usable = !expired
        }

        return LicenseFileCheck(
            valid: usable,
            status: status,
            expired: expired,
            reason: usable ? nil : .expired,
            latestSeenAt: time
        )
    }
}

extension LicenseFileContents.License {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        keyHash = try container.decode(String.self, forKey: .keyHash)
        expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        activatedAt = try container.decodeIfPresent(Date.self, forKey: .activatedAt)
        status = try container.decode(LicenseStatus.self, forKey: .status)
        expired = try container.decode(Bool.self, forKey: .expired)
        // A License API from before trials writes no `trial` field, and it has no trial licenses.
        trial = try container.decodeIfPresent(Bool.self, forKey: .trial) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case id, name, keyHash, expiresAt, activatedAt, status, expired, trial
    }
}
