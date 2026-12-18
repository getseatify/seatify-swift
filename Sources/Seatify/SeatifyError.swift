import Foundation

/// An error that a Seatify client throws.
///
/// Only a 2xx answer with a valid signature grants access. Every other case means that the
/// application must not trust the answer.
///
/// A later version of the SDK can add an error. Add `@unknown default` to a `switch` that lists
/// every error.
///
/// The `errorDescription` of each error is written for developers, such as for a log. Show the
/// users of the application your own message for each error.
public enum SeatifyError: Error, Sendable, Equatable {
    /// An embedded signing key is not a Base64 Ed25519 public key, or `signingKeyID` names no
    /// embedded key. The associated value is the key ID.
    case invalidSigningKey(id: String)

    /// The API answered with the status 400. The request was wrong.
    ///
    /// `fields` maps the name of each field that is not valid to a message. A field of a nested
    /// object has a path, such as `device.fingerprint`. The dictionary is empty when no field is
    /// wrong, such as when the signing key is not known.
    case invalidRequest(message: String, fields: [String: String])

    /// The License API answered with the status 401. The publishable key is missing, deleted or
    /// not valid.
    case invalidPublishableKey(message: String)

    /// The Distribution API answered with the status 401. The license key is missing or not
    /// known. A `licensed` product requires a license key.
    case invalidLicenseKey(message: String)

    /// The Distribution API answered with the status 404. No product has the product ID of the
    /// client.
    case productNotFound

    /// The API answered with the status 429. The application sent too many requests.
    ///
    /// `retryAfter` is the number of seconds to wait. It is `nil` when the answer has no
    /// `Retry-After` header in seconds.
    case rateLimited(retryAfter: TimeInterval?)

    /// The API answered with a status that the client does not expect, such as 500.
    case unexpectedStatus(status: Int, message: String)

    /// The answer has no valid signature. Something changed the answer on the way, or no embedded
    /// key has the key ID of the signature. Handle the answer as if the API could not be reached.
    case invalidSignature

    /// The signature is valid, but the signed date of the answer is too far from the clock of the
    /// device. The clock of the device is probably wrong. A client throws this error only when the
    /// application sets `maximumClockSkew`.
    case clockMismatch(signedAt: Date)

    /// The signature is valid, but the body is not the JSON that the client expects.
    case unreadableAnswer

    /// The request did not reach the API, or the answer did not arrive.
    case network(URLError)

    /// ``SystemDeviceIdentity`` cannot read the fingerprint of the device.
    ///
    /// On iOS, `status` is the status of the Keychain. The status `errSecInteractionNotAllowed`
    /// means that the device has not been unlocked since it started. Try again after the user
    /// unlocks the device. On macOS, `status` is an `IOReturn`.
    case fingerprintUnavailable(status: Int32)

    /// The license that the SDK stores in the Keychain cannot be read, written or deleted.
    ///
    /// `status` is the status of the Keychain. The status `errSecInteractionNotAllowed` means that
    /// the device has not been unlocked since it started. Try again after the user unlocks the
    /// device. The status `errSecDecode` means that the stored value cannot be read.
    case storageUnavailable(status: Int32)

    /// The License API refused the license. ``LicenseManager`` throws this error when it cannot
    /// activate or release a license.
    ///
    /// `reason` says why. Show the user a message for the reason, such as a message that all
    /// device slots are taken for ``LicenseReason/deviceLimitReached``.
    case licenseRefused(reason: LicenseReason)

    /// The manager already stores a license. The stored license does not change.
    ///
    /// ``LicenseManager/startTrial(customer:)`` throws this error when the stored license is not a
    /// trial. Call ``LicenseManager/release()`` first when the user must start a trial on this
    /// device. ``LicenseManager/importLicense(licenseKey:customer:licenseFile:latestSeenAt:)``
    /// throws this error for every stored license.
    case licenseAlreadyStored

    /// The license file failed a check. The file is damaged or changed, no embedded key has its
    /// key ID, it has another algorithm, or it is for another license or another device.
    ///
    /// Remove the stored file, and ask the user to connect to the internet.
    case invalidLicenseFile

    /// The license file has expired. `expiresAt` is the end of the lifetime of the file.
    ///
    /// Ask the user to connect to the internet. The next check-out gives a new file.
    case licenseFileExpired(expiresAt: Date)

    /// The clock of the device shows a time that is earlier than a time that the application has
    /// already seen. `latestSeenAt` is that time.
    ///
    /// A clock that is set back must not make an old license file valid again. Do not use the
    /// file until the clock is correct or the License API can be reached.
    case clockMovedBack(latestSeenAt: Date)

    /// The downloaded file is not the file of the artifact. The SHA-256 differs, no embedded key
    /// has the key ID of the signature, or the signature is not valid.
    ///
    /// Delete the file, and do not install it.
    case invalidArtifact
}

extension SeatifyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidSigningKey(let id):
            "The embedded signing key \(id) is not valid."
        case .invalidRequest(let message, _), .invalidPublishableKey(let message), .invalidLicenseKey(let message),
             .unexpectedStatus(_, let message):
            message
        case .productNotFound:
            "The product was not found."
        case .rateLimited:
            "There are too many requests. Try again later."
        case .invalidSignature:
            "The answer has no valid signature."
        case .clockMismatch:
            "The clock of this device is not correct."
        case .unreadableAnswer:
            "The answer cannot be read."
        case .network(let error):
            error.localizedDescription
        case .fingerprintUnavailable:
            "The fingerprint of this device cannot be read."
        case .storageUnavailable:
            "The stored license cannot be read or saved."
        case .licenseRefused(let reason):
            "The License API refused the license. The reason is \(reason.rawValue)."
        case .licenseAlreadyStored:
            "A license is already stored on this device."
        case .invalidLicenseFile:
            "The license file is not valid."
        case .licenseFileExpired:
            "The license file has expired."
        case .clockMovedBack:
            "The clock of this device is not correct."
        case .invalidArtifact:
            "The downloaded file is not valid."
        }
    }
}
