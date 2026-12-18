/// A source of the device that the client sends to the License API.
///
/// The client uses ``SystemDeviceIdentity`` when the application passes no identity. Conform your
/// own type when the application already identifies the device in another way. To use a fixed
/// fingerprint, pass a ``Device``.
public protocol DeviceIdentity: Sendable {
    /// Returns the device that the application runs on.
    ///
    /// Return the same fingerprint every time. A new fingerprint is a new device, and the new
    /// device takes another device slot of the license.
    ///
    /// - Throws: An error of your own type when the device cannot be read. The error reaches the
    ///   caller of the client method without a change.
    func device() throws -> Device
}
