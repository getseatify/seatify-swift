import Foundation

struct SystemDetails: Sendable, Equatable {
    var platform: String?
    var platformVersion: String?
    var arch: String?
    var model: String?
    var appVersion: String?
    var appBuild: String?
    var locale: String?

    init(_ details: DeviceDetails, bundleInfo: [String: Any]? = Bundle.main.infoDictionary) {
        if details.contains(.platform) {
            platform = Platform.current.rawValue
            platformVersion = Self.versionString(ProcessInfo.processInfo.operatingSystemVersion)
            arch = Self.processorArchitecture.rawValue
        }
        if details.contains(.application) {
            appVersion = bundleInfo?["CFBundleShortVersionString"] as? String
            appBuild = bundleInfo?["CFBundleVersion"] as? String
        }
        if details.contains(.model) {
            model = Self.deviceModel
        }
        if details.contains(.locale) {
            // Locale.current has only the languages that the application supports, so it would hide
            // the language of a user whose language is missing from the application.
            locale = Locale.preferredLanguages.first
        }
    }

    // Apple writes the first release of a version without the patch number, such as "15.2".
    static func versionString(_ version: OperatingSystemVersion) -> String {
        let release = "\(version.majorVersion).\(version.minorVersion)"
        return version.patchVersion == 0 ? release : "\(release).\(version.patchVersion)"
    }

    // Architecture.current is the architecture of the build. An Intel build under Rosetta and an
    // Apple silicon build on the same Mac would keep changing the stored value.
    static var processorArchitecture: Architecture {
        var isARM: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.optional.arm64", &isARM, &size, nil, 0) == 0, isARM == 1 else {
            return .current
        }
        return .arm64
    }

    static var deviceModel: String? {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
        #elseif os(macOS) || targetEnvironment(macCatalyst)
        systemString("hw.model")
        #else
        // On iOS, hw.model is the name of the logic board, such as "D83AP".
        systemString("hw.machine")
        #endif
    }

    static func systemString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else {
            return nil
        }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
