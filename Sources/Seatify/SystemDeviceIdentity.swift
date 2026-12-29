import CryptoKit
import Foundation
#if os(macOS)
import IOKit
import SystemConfiguration
#endif

/// The default device identity of the SDK.
///
/// On macOS, the fingerprint is the SHA-256 in lower-case hex of `IOPlatformUUID`, which is the
/// hardware UUID of the Mac. The fingerprint stays the same when the application is reinstalled
/// and when macOS is updated. Every application that uses the SDK on one Mac sends the same
/// fingerprint, so the device is the same for all products of a vendor. The SDK sends no hostname
/// unless the application passes `includesHostname: true`. The hostname is then the computer name
/// from the Sharing settings. The computer name often contains the name of the user, such as
/// "Anna's MacBook Pro".
///
/// On iOS, the fingerprint is a random UUID. The SDK stores the UUID in the Keychain the first
/// time that it is needed. The Keychain item is not synced to other devices, and a backup does not
/// move it to a new device. In current versions of iOS, the item stays when the user removes the
/// application. iOS gives each application its own Keychain, so two applications of one vendor
/// have different fingerprints. To share one fingerprint, give both applications the same
/// `keychainAccessGroup`. The device has no hostname, because iOS returns only a generic name such
/// as "iPhone".
///
/// The raw hardware UUID never leaves the device.
public struct SystemDeviceIdentity: DeviceIdentity {
    let includesHostname: Bool

    #if os(macOS)
    /// Creates the identity that reads the hardware UUID of the Mac.
    ///
    /// - Parameter includesHostname: Pass `true` to send the computer name as the hostname. The
    ///   dashboard shows the device without a name when the SDK sends no hostname.
    public init(includesHostname: Bool = false) {
        self.includesHostname = includesHostname
    }
    #else
    let keychain: KeychainFingerprint

    /// - Parameters:
    ///   - keychainAccessGroup: The Keychain access group that stores the fingerprint. Pass a group
    ///     that several of your applications share to give them one fingerprint. The group must be
    ///     listed in the Keychain Sharing entitlement of each application. Pass `nil` to use the
    ///     default group of the application.
    ///   - includesHostname: This parameter has no effect on iOS, because the device never has a
    ///     hostname there.
    public init(keychainAccessGroup: String? = nil, includesHostname: Bool = false) {
        self.includesHostname = includesHostname
        keychain = KeychainFingerprint(accessGroup: keychainAccessGroup, service: "dev.seatify", items: SystemKeychainItems())
    }
    #endif

    /// Returns the device that the application runs on.
    ///
    /// - Throws: ``SeatifyError/fingerprintUnavailable(status:)`` when the fingerprint cannot be
    ///   read. On iOS, this happens when the device has not been unlocked since it started.
    public func device() throws -> Device {
        #if os(macOS)
        Device(
            fingerprint: Self.hexSHA256(try Self.platformUUID()),
            hostname: includesHostname ? Self.hostname(fromComputerName: SCDynamicStoreCopyComputerName(nil, nil) as String?) : nil
        )
        #else
        Device(fingerprint: try keychain.fingerprint())
        #endif
    }

    #if os(macOS)
    static func hexSHA256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func platformUUID() throws -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != IO_OBJECT_NULL else {
            throw SeatifyError.fingerprintUnavailable(status: kIOReturnNotFound)
        }
        defer { IOObjectRelease(service) }

        let property = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)
        guard let uuid = property?.takeRetainedValue() as? String, !uuid.isEmpty else {
            throw SeatifyError.fingerprintUnavailable(status: kIOReturnNotFound)
        }
        return uuid
    }

    static func hostname(fromComputerName computerName: String?) -> String? {
        guard let name = computerName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        // The License API refuses a hostname that is longer than 191 characters, and it counts
        // Unicode scalars. A long computer name must not make a claim fail.
        return String(String.UnicodeScalarView(name.unicodeScalars.prefix(191)))
    }
    #endif
}
