import CryptoKit
import Foundation
@testable import Seatify

// The factory builds license files the way the API does, so a test can change one part of a file.
struct LicenseFileFactory: Sendable {
    static let keyID = "filekey000000001"
    static let licenseKey = "ATLAS-7AB34-BAMJ7-SB9H4-QXJTT"
    static let fingerprint = "test-fingerprint"
    static let issuedAt = "2027-01-15T08:00:00Z"
    static let expiresAt = "2027-02-14T08:00:00Z"

    struct Contents {
        var issued = LicenseFileFactory.issuedAt
        var expiry = LicenseFileFactory.expiresAt
        var fingerprintHash: String?
        var keyHash = sha256Hex(LicenseFileFactory.licenseKey)
        var licenseExpiresAt: String? = "2027-06-01T00:00:00Z"
        var strategy = "expire"
        var gracePeriodSeconds: Int?
        var trial: Bool? = false
        var heartbeat = #"{"required":false,"interval_seconds":null,"grace_seconds":null}"#
        // A file from an older License API does not have this field.
        var processHeartbeat: String?

        var json: String {
            let scope = fingerprintHash.map { #"{"fingerprint_hash":"\#($0)"}"# } ?? "null"
            let expiresAt = licenseExpiresAt.map { #""\#($0)""# } ?? "null"
            let grace = gracePeriodSeconds.map(String.init) ?? "null"
            let processField = processHeartbeat.map { #""process_heartbeat":\#($0),"# } ?? ""
            let trialField = trial.map { #","trial":\#($0)"# } ?? ""
            return #"""
            {"meta":{"issued":"\#(issued)","expiry":"\#(expiry)","ttl":2592000,"scope":\#(scope)},\#
            "license":{"id":"lic00000000000001","name":"ATLAS Perpetual Desktop #0016","key_hash":"\#(keyHash)",\#
            "expires_at":\#(expiresAt),"activated_at":"2026-01-29T01:41:17Z","status":"active","expired":false\#(trialField)},\#
            "limits":{"max_devices":6,"max_seats":null,"max_processes":1},\#
            "entitlements":[{"code":"API_ACCESS","name":"API Access"},{"code":"AUDIT_LOG","name":"Audit Log"}],\#
            "heartbeat":\#(heartbeat),\#(processField)\#
            "expiration":{"strategy":"\#(strategy)","grace_period_seconds":\#(grace)}}
            """#
        }
    }

    struct Envelope {
        var enc: String
        var sig: String
        var alg: String
        var kid: String
    }

    let key = Curve25519.Signing.PrivateKey()

    var publicKey: String {
        key.publicKey.rawRepresentation.base64EncodedString()
    }

    var signingKeys: [String: String] {
        [Self.keyID: publicKey]
    }

    static var deviceContents: Contents {
        Contents(fingerprintHash: sha256Hex(fingerprint))
    }

    // `keyFingerprint` is the fingerprint in the AES key. It is separate from the scope, so a test
    // can build a file whose key and scope do not match.
    func certificate(
        _ contents: Contents = Contents(),
        algorithm: LicenseFileAlgorithm,
        keyFingerprint: String? = nil,
        lineEnding: String = "\n",
        changeEnvelope: (inout Envelope) -> Void = { _ in }
    ) -> String {
        let data = Data(contents.json.utf8)

        let enc: String
        switch algorithm {
        case .plain:
            enc = data.base64EncodedString()
        case .encrypted:
            let material = Self.licenseKey + (keyFingerprint.map(Self.sha256Hex) ?? "")
            let aesKey = SymmetricKey(data: SHA256.hash(data: Data(material.utf8)))
            let box = try! AES.GCM.seal(data, using: aesKey)
            enc = [box.ciphertext, Data(box.nonce), box.tag].map { $0.base64EncodedString() }.joined(separator: ".")
        }

        let signature = try! key.signature(for: Data(("license/" + enc).utf8)).base64EncodedString()
        var envelope = Envelope(enc: enc, sig: signature, alg: algorithm.rawValue, kid: Self.keyID)
        changeEnvelope(&envelope)

        return Self.wrap(#"{"enc":"\#(envelope.enc)","sig":"\#(envelope.sig)","alg":"\#(envelope.alg)","kid":"\#(envelope.kid)"}"#, lineEnding: lineEnding)
    }

    static func wrap(_ payload: String, lineEnding: String = "\n") -> String {
        let encoded = Data(payload.utf8).base64EncodedString()
        var lines = ["-----BEGIN SEATIFY LICENSE FILE-----"]
        var start = encoded.startIndex
        while start < encoded.endIndex {
            let end = encoded.index(start, offsetBy: 80, limitedBy: encoded.endIndex) ?? encoded.endIndex
            lines.append(String(encoded[start..<end]))
            start = end
        }
        lines.append("-----END SEATIFY LICENSE FILE-----")
        return lines.joined(separator: lineEnding)
    }

    static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct FailingIdentity: DeviceIdentity {
    struct Failure: Error, Equatable {}

    func device() throws -> Device {
        throw Failure()
    }
}
