/// The channel of a release.
///
/// An update check sees its channel and every more stable channel. The ``dev`` channel sees only
/// ``dev`` releases.
public enum ReleaseChannel: Sendable, Hashable, Decodable {
    /// Releases without a pre-release part, such as `2.1.0`.
    case stable

    /// Release candidates, such as `2.1.0-rc.1`.
    case rc

    /// Beta releases, such as `2.1.0-beta.1`.
    case beta

    /// Alpha releases, such as `2.1.0-alpha.1`.
    case alpha

    /// Every other pre-release, such as `2.1.0-nightly.5`.
    case dev

    /// A channel that this version of the SDK does not know. The associated value is the channel
    /// as the Distribution API sent it.
    case unknown(String)

    /// Creates the case of a channel as the Distribution API sends it. A channel that this version
    /// of the SDK does not know becomes ``unknown(_:)``.
    public init(rawValue: String) {
        switch rawValue {
        case "stable": self = .stable
        case "rc": self = .rc
        case "beta": self = .beta
        case "alpha": self = .alpha
        case "dev": self = .dev
        default: self = .unknown(rawValue)
        }
    }

    /// The channel as the Distribution API sends it, such as `beta`.
    public var rawValue: String {
        switch self {
        case .stable: "stable"
        case .rc: "rc"
        case .beta: "beta"
        case .alpha: "alpha"
        case .dev: "dev"
        case .unknown(let value): value
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
}
