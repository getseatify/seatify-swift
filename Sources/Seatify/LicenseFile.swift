import CryptoKit
import Foundation

/// Opens a license file that ``LicenseClient/checkOut(licenseKey:device:)`` returned or that the
/// dashboard issued.
///
/// Opening a file needs no network and no ``LicenseClient``.
///
/// ```swift
/// let contents = try LicenseFile.open(
///     storedLicenseFile,
///     licenseKey: storedLicenseKey,
///     signingKeys: ["<key id>": "<public key in Base64>"],
///     algorithm: .encrypted
/// )
/// let check = try contents.check(latestSeenAt: storedLatestSeenAt)
/// ```
public enum LicenseFile {
    /// Verifies a license file and returns its contents.
    ///
    /// The method checks the signature of the file with the embedded key that the file names. It
    /// decrypts an encrypted file, and it checks that the file is for this license key. A file for
    /// one device must also be for this device. The method reads the device only for such a file.
    ///
    /// - Parameters:
    ///   - licenseFile: The license file as the check-out returned it.
    ///   - licenseKey: The license key that the application stored. The method ignores spaces
    ///     around the key and its case, as the License API does.
    ///   - signingKeys: The embedded public keys. Each key ID maps to an Ed25519 public key in
    ///     Base64.
    ///   - algorithm: The algorithm of the license files of the policy.
    ///   - deviceIdentity: The source of the fingerprint of this device. The default is
    ///     ``SystemDeviceIdentity``.
    /// - Returns: The contents. Call ``LicenseFileContents/check(now:latestSeenAt:maximumClockSkew:)``
    ///   before the application uses them.
    /// - Throws: ``SeatifyError/invalidLicenseFile`` when a check fails,
    ///   ``SeatifyError/invalidSigningKey(id:)`` when an embedded key is not a Base64 Ed25519 public
    ///   key, or the error of the device identity.
    public static func open(
        _ licenseFile: String,
        licenseKey: String,
        signingKeys: [String: String],
        algorithm: LicenseFileAlgorithm,
        deviceIdentity: any DeviceIdentity = SystemDeviceIdentity()
    ) throws -> LicenseFileContents {
        let licenseKey = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        var publicKeys: [String: Curve25519.Signing.PublicKey] = [:]
        for (id, encodedKey) in signingKeys {
            guard let keyData = Data(base64Encoded: encodedKey),
                  let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
            else { throw SeatifyError.invalidSigningKey(id: id) }
            publicKeys[id] = publicKey
        }

        let body = licenseFile
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("-----") }
            .joined()

        guard let envelopeData = Data(base64Encoded: body),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: envelopeData),
              envelope.alg == algorithm.rawValue,
              let publicKey = publicKeys[envelope.kid],
              let signature = Data(base64Encoded: envelope.sig),
              publicKey.isValidSignature(signature, for: Data(("license/" + envelope.enc).utf8))
        else { throw SeatifyError.invalidLicenseFile }

        var fingerprint: String?
        let readFingerprint = {
            if let fingerprint { return fingerprint }
            // The License API removes white space around a fingerprint before it hashes the
            // fingerprint. It keeps a zero width space, which the character set of Foundation contains.
            let whitespace = CharacterSet.whitespacesAndNewlines.subtracting(CharacterSet(charactersIn: "\u{200B}"))
            let read = try deviceIdentity.device().fingerprint.trimmingCharacters(in: whitespace)
            fingerprint = read
            return read
        }

        let data: Data
        var decryptedForDevice = false
        switch algorithm {
        case .plain:
            guard let decoded = Data(base64Encoded: envelope.enc) else { throw SeatifyError.invalidLicenseFile }
            data = decoded
        case .encrypted:
            let parts = envelope.enc.split(separator: ".", omittingEmptySubsequences: false).map { Data(base64Encoded: String($0)) }
            guard parts.count == 3,
                  let ciphertext = parts[0], let iv = parts[1], let tag = parts[2],
                  let nonce = try? AES.GCM.Nonce(data: iv),
                  let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            else { throw SeatifyError.invalidLicenseFile }

            // The scope of the file is inside the ciphertext, so the key of a file for the whole
            // license is tried first. AES-GCM refuses a wrong key, and the device is read only for
            // a file for one device.
            if let decrypted = try? AES.GCM.open(box, using: fileKey(licenseKey)) {
                data = decrypted
            } else {
                let deviceKey = fileKey(licenseKey + sha256Hex(try readFingerprint()))
                guard let decrypted = try? AES.GCM.open(box, using: deviceKey) else { throw SeatifyError.invalidLicenseFile }
                data = decrypted
                decryptedForDevice = true
            }
        }

        guard let contents = try? LicenseClient.decoder.decode(LicenseFileContents.self, from: data),
              contents.license.keyHash == sha256Hex(licenseKey)
        else { throw SeatifyError.invalidLicenseFile }

        if let scope = contents.meta.scope {
            guard scope.fingerprintHash == sha256Hex(try readFingerprint()) else { throw SeatifyError.invalidLicenseFile }
        } else if decryptedForDevice {
            throw SeatifyError.invalidLicenseFile
        }

        return contents
    }

    private struct Envelope: Decodable {
        let enc: String
        let sig: String
        let alg: String
        let kid: String
    }

    private static func fileKey(_ material: String) -> SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data(material.utf8)))
    }

    private static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
