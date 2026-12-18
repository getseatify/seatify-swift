/// The architecture of an artifact in the Distribution API.
public enum Architecture: Sendable, Hashable, Decodable {
    /// 64-bit Intel and AMD processors.
    case amd64

    /// 64-bit ARM processors, such as Apple silicon.
    case arm64

    /// 32-bit Intel and AMD processors.
    case x86

    /// 32-bit ARM processors.
    case arm

    /// A build that runs on more than one architecture, such as a universal macOS application.
    case universal

    /// An architecture that this version of the SDK does not know. The associated value is the
    /// architecture as the Distribution API sent it.
    case unknown(String)

    /// The architecture of the running build. An Intel build that runs on Apple silicon under
    /// Rosetta is ``amd64``.
    public static var current: Architecture {
        #if arch(x86_64)
        .amd64
        #else
        .arm64
        #endif
    }

    /// Creates the case of an architecture as the Distribution API sends it. An architecture that
    /// this version of the SDK does not know becomes ``unknown(_:)``.
    public init(rawValue: String) {
        switch rawValue {
        case "amd64": self = .amd64
        case "arm64": self = .arm64
        case "x86": self = .x86
        case "arm": self = .arm
        case "universal": self = .universal
        default: self = .unknown(rawValue)
        }
    }

    /// The architecture as the Distribution API sends it, such as `arm64`.
    public var rawValue: String {
        switch self {
        case .amd64: "amd64"
        case .arm64: "arm64"
        case .x86: "x86"
        case .arm: "arm"
        case .universal: "universal"
        case .unknown(let value): value
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
}
