/// The status of a license.
///
/// The status is the state of the license. The status alone does not show whether the application
/// can use the license. Decide on ``LicenseCheck/valid``, and show the status to the user.
public enum LicenseStatus: Sendable, Hashable, Decodable {
    /// The license can be used, and its expiry date has not passed.
    case active

    /// The expiry date has passed, but the grace period of the policy has not ended.
    case grace

    /// The expiry date and the grace period have passed. The license can still be valid when the
    /// policy uses Keep access or Perpetual fallback.
    case expired

    /// The vendor suspended the license.
    case suspended

    /// A status that is not in this version of the SDK. The associated value is the status as the
    /// License API sent it.
    case unknown(String)

    /// Creates the case of a status as the License API sends it. A status that is not in this
    /// version of the SDK becomes ``unknown(_:)``.
    public init(rawValue: String) {
        switch rawValue {
        case "active": self = .active
        case "grace": self = .grace
        case "expired": self = .expired
        case "suspended": self = .suspended
        default: self = .unknown(rawValue)
        }
    }

    /// The status as the License API sends it, such as `active`.
    public var rawValue: String {
        switch self {
        case .active: "active"
        case .grace: "grace"
        case .expired: "expired"
        case .suspended: "suspended"
        case .unknown(let value): value
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
}
