/// The platform of an artifact in the Distribution API.
public enum Platform: Sendable, Hashable, Decodable {
    /// macOS.
    case darwin

    /// Windows.
    case windows

    /// Linux.
    case linux

    /// iOS and iPadOS.
    case ios

    /// Android.
    case android

    /// FreeBSD.
    case freebsd

    /// A platform that this version of the SDK does not know. The associated value is the
    /// platform as the Distribution API sent it.
    case unknown(String)

    /// The platform of the running build. A Mac Catalyst application is ``darwin``.
    public static var current: Platform {
        #if os(macOS) || targetEnvironment(macCatalyst)
        .darwin
        #else
        .ios
        #endif
    }

    /// Creates the case of a platform as the Distribution API sends it. A platform that this
    /// version of the SDK does not know becomes ``unknown(_:)``.
    public init(rawValue: String) {
        switch rawValue {
        case "darwin": self = .darwin
        case "windows": self = .windows
        case "linux": self = .linux
        case "ios": self = .ios
        case "android": self = .android
        case "freebsd": self = .freebsd
        default: self = .unknown(rawValue)
        }
    }

    /// The platform as the Distribution API sends it, such as `darwin`.
    public var rawValue: String {
        switch self {
        case .darwin: "darwin"
        case .windows: "windows"
        case .linux: "linux"
        case .ios: "ios"
        case .android: "android"
        case .freebsd: "freebsd"
        case .unknown(let value): value
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
}
