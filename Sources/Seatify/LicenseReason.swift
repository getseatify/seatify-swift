/// The cause of a refused answer of the License API or the Distribution API.
///
/// A refused answer has the status 200. ``LicenseCheck/valid``, ``LicenseRelease/released`` or
/// ``UpdateCheck/valid`` is `false`, and the reason says why.
public enum LicenseReason: Sendable, Hashable, Decodable {
    /// No license has this key. Ask the user to check the key.
    case licenseNotFound

    /// The license belongs to another product than the publishable key. Ask the user to check the
    /// key.
    case productMismatch

    /// The license is suspended.
    case suspended

    /// The license has expired, and the policy uses Expire.
    case expired

    /// The policy binds devices, and the request has no device.
    case deviceRequired

    /// The policy binds customers, and the claim has no customer.
    case customerRequired

    /// All device slots of the license are taken. The user must release another device first.
    case deviceLimitReached

    /// All seats of the license are taken.
    case seatLimitReached

    /// The device has no binding on this license, or its heartbeat lease has ended. Claim the
    /// license again.
    case notClaimed

    /// The policy does not require heartbeats. Stop sending them.
    case heartbeatNotRequired

    /// The policy does not allow offline validation.
    case offlineValidationNotEnabled

    /// The policy does not count concurrent runs.
    case processTrackingNotEnabled

    /// All process slots of the device are taken.
    case processLimitReached

    /// The device has no running process with this process ID.
    case processNotSpawned

    /// The product has no trial, or new trials are not allowed and the device has no trial.
    case trialNotEnabled

    /// The vendor has reached the trial limit of its plan, and the device has no trial.
    case trialLimitReached

    /// The license is a trial license. The device of a trial license cannot be released.
    case releaseNotAllowed

    /// A reason that this version of the SDK does not know. The associated value is the reason as
    /// the API sent it.
    case unknown(String)

    /// Creates the case of a reason as the API sends it. A reason that this version of
    /// the SDK does not know becomes ``unknown(_:)``.
    public init(rawValue: String) {
        switch rawValue {
        case "license_not_found": self = .licenseNotFound
        case "product_mismatch": self = .productMismatch
        case "suspended": self = .suspended
        case "expired": self = .expired
        case "device_required": self = .deviceRequired
        case "customer_required": self = .customerRequired
        case "device_limit_reached": self = .deviceLimitReached
        case "seat_limit_reached": self = .seatLimitReached
        case "not_claimed": self = .notClaimed
        case "heartbeat_not_required": self = .heartbeatNotRequired
        case "offline_validation_not_enabled": self = .offlineValidationNotEnabled
        case "process_tracking_not_enabled": self = .processTrackingNotEnabled
        case "process_limit_reached": self = .processLimitReached
        case "process_not_spawned": self = .processNotSpawned
        case "trial_not_enabled": self = .trialNotEnabled
        case "trial_limit_reached": self = .trialLimitReached
        case "release_not_allowed": self = .releaseNotAllowed
        default: self = .unknown(rawValue)
        }
    }

    /// The reason as the API sends it, such as `not_claimed`.
    public var rawValue: String {
        switch self {
        case .licenseNotFound: "license_not_found"
        case .productMismatch: "product_mismatch"
        case .suspended: "suspended"
        case .expired: "expired"
        case .deviceRequired: "device_required"
        case .customerRequired: "customer_required"
        case .deviceLimitReached: "device_limit_reached"
        case .seatLimitReached: "seat_limit_reached"
        case .notClaimed: "not_claimed"
        case .heartbeatNotRequired: "heartbeat_not_required"
        case .offlineValidationNotEnabled: "offline_validation_not_enabled"
        case .processTrackingNotEnabled: "process_tracking_not_enabled"
        case .processLimitReached: "process_limit_reached"
        case .processNotSpawned: "process_not_spawned"
        case .trialNotEnabled: "trial_not_enabled"
        case .trialLimitReached: "trial_limit_reached"
        case .releaseNotAllowed: "release_not_allowed"
        case .unknown(let value): value
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
}
