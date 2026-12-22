/// The details that the SDK sends about the device and the application.
///
/// The Seatify dashboard shows the details on the device, and it counts the devices for each version
/// of your application. The details decide nothing about the license.
///
/// The SDK sends ``platform`` and ``application`` by default. Pass an empty set to send no details:
///
/// ```swift
/// let client = try LicenseClient(
///     publishableKey: "sfy_pk_...",
///     signingKeyID: "<key id>",
///     signingKeys: ["<key id>": "<public key in Base64>"],
///     deviceDetails: []
/// )
/// ```
///
/// The SDK sends the details with a claim, a validation, a heartbeat, a check-out and a trial start.
/// Seatify stores them only when the policy of the license binds devices. The country of the device
/// is not one of these details. Seatify takes the country from the request itself, also when the set
/// is empty.
public struct DeviceDetails: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The platform, the version of the operating system and the architecture of the processor. A Mac
    /// with Apple silicon reports ``Architecture/arm64``, also when the application is an Intel build
    /// that runs under Rosetta.
    public static let platform = DeviceDetails(rawValue: 1 << 0)

    /// The version and the build of the application. The SDK reads `CFBundleShortVersionString` and
    /// `CFBundleVersion` of the main bundle.
    public static let application = DeviceDetails(rawValue: 1 << 1)

    /// The model identifier of the device, such as `Mac15,3`.
    public static let model = DeviceDetails(rawValue: 1 << 2)

    /// The preferred language of the user as a language tag, such as `de-DE`.
    public static let locale = DeviceDetails(rawValue: 1 << 3)
}
