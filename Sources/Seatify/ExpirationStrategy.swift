/// The After expiry rule of a policy. The rule decides whether an expired license can still be
/// used.
public enum ExpirationStrategy: Sendable, Hashable, Decodable {
    /// An expired license cannot be used.
    case expire

    /// An expired license can still be used.
    case keepAccess

    /// An expired license can still be used. The license keeps the releases that came out before
    /// it expired.
    case perpetualFallback

    /// A rule that this version of the SDK does not know. The associated value is the rule as the
    /// License API sent it. The SDK handles an unknown rule like ``expire``.
    case unknown(String)

    /// Creates the case of a rule as the License API sends it. A rule that this version of the SDK
    /// does not know becomes ``unknown(_:)``.
    public init(rawValue: String) {
        switch rawValue {
        case "expire": self = .expire
        case "keep_access": self = .keepAccess
        case "perpetual_fallback": self = .perpetualFallback
        default: self = .unknown(rawValue)
        }
    }

    /// The rule as the License API sends it, such as `keep_access`.
    public var rawValue: String {
        switch self {
        case .expire: "expire"
        case .keepAccess: "keep_access"
        case .perpetualFallback: "perpetual_fallback"
        case .unknown(let value): value
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
}
