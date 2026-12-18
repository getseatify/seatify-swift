import Foundation

/// A device that the License API binds to a license.
///
/// A device also conforms to ``DeviceIdentity``. Pass a device to the client when the application
/// already has its own fingerprint.
public struct Device: Sendable, Equatable {
    /// The value that identifies the device. The License API compares the fingerprint as an exact
    /// string, and a different fingerprint is a different device. The License API accepts up to
    /// 1024 characters.
    public var fingerprint: String

    /// The name of the device. The dashboard shows the device by this name. The License API
    /// accepts up to 191 characters.
    public var hostname: String?

    /// - Parameters:
    ///   - fingerprint: The value that identifies the device. Use the same value every time.
    ///   - hostname: The name of the device, or `nil` when the device has no useful name.
    public init(fingerprint: String, hostname: String? = nil) {
        self.fingerprint = fingerprint
        self.hostname = hostname
    }
}

extension Device: DeviceIdentity {
    /// Returns this device.
    public func device() -> Device {
        self
    }
}
