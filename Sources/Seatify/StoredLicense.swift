import Foundation

struct StoredLicense: Sendable, Equatable {
    var licenseKey: String
    var user: LicenseUser?
    var latestSeenAt: Date
    var licenseFile: String?
    // A license file has the heartbeat settings and the process settings of the policy, and they
    // replace the stored intervals. The manager still stores the intervals, because a file from an
    // older License API has no process settings. A validation can also show new settings before the
    // check-out of a new file succeeds.
    var heartbeatInterval: Int? = nil
    var processHeartbeatInterval: Int? = nil
    // The License API refuses the release of a trial license, so the manager must know a trial
    // without a request.
    var trial = false
    // A newer version of the SDK can store fields that this version does not know. A save keeps
    // them, so the newer version finds them again after the application is updated.
    var unknownFields: Data? = nil
    // A start without a network shows the last refusal again. A refusal only denies access, so a
    // changed Keychain item cannot grant access through it.
    var refusal: StoredRefusal? = nil
}

struct StoredRefusal: Sendable, Equatable {
    var reason: LicenseReason
    var license: RefusedLicense?
}

// The license key and the user of a refused license are those of the stored license.
struct RefusedLicense: Sendable, Equatable {
    var id: String
    var name: String?
    var status: LicenseStatus
    var expired: Bool
    var expiresAt: Date?
    var entitlements: [LicenseCheck.Entitlement]
    var limits: LicenseCheck.Limits
    var verifiedAt: Date
}
