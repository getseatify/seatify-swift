import Foundation
import Testing
@testable import Seatify

@Suite struct LicenseFileTests {
    let factory = LicenseFileFactory()
    let device = Device(fingerprint: LicenseFileFactory.fingerprint)

    func open(
        _ certificate: String,
        licenseKey: String = LicenseFileFactory.licenseKey,
        algorithm: LicenseFileAlgorithm,
        deviceIdentity: any DeviceIdentity = FailingIdentity()
    ) throws -> LicenseFileContents {
        try LicenseFile.open(
            certificate,
            licenseKey: licenseKey,
            signingKeys: factory.signingKeys,
            algorithm: algorithm,
            deviceIdentity: deviceIdentity
        )
    }

    @Test func aPlainFileForTheLicenseOpensWithoutTheDevice() throws {
        let contents = try open(factory.certificate(algorithm: .plain), algorithm: .plain)

        #expect(contents.meta.issuedAt == LicenseClient.parseRFC3339(LicenseFileFactory.issuedAt))
        #expect(contents.meta.expiresAt == LicenseClient.parseRFC3339(LicenseFileFactory.expiresAt))
        #expect(contents.meta.ttl == 2592000)
        #expect(contents.meta.scope == nil)
        #expect(contents.license.id == "lic00000000000001")
        #expect(contents.license.name == "ATLAS Perpetual Desktop #0016")
        #expect(contents.license.keyHash == LicenseFileFactory.sha256Hex(LicenseFileFactory.licenseKey))
        #expect(contents.license.expiresAt == LicenseClient.parseRFC3339("2027-06-01T00:00:00Z"))
        #expect(contents.license.activatedAt == LicenseClient.parseRFC3339("2026-01-29T01:41:17Z"))
        #expect(contents.license.status == .active)
        #expect(!contents.license.expired)
        #expect(!contents.license.trial)
        #expect(contents.limits.maxDevices == 6)
        #expect(contents.limits.maxSeats == nil)
        #expect(contents.limits.maxProcesses == 1)
        #expect(contents.entitlements.map(\.code) == ["API_ACCESS", "AUDIT_LOG"])
        #expect(contents.heartbeat.required == false)
        #expect(contents.expiration.strategy == .expire)
        #expect(contents.expiration.gracePeriodSeconds == nil)
    }

    @Test func aFileOfATrialLicenseShowsTheTrial() throws {
        let contents = try open(factory.certificate(LicenseFileFactory.Contents(trial: true), algorithm: .plain), algorithm: .plain)

        #expect(contents.license.trial)
    }

    @Test func aFileWithoutTheTrialFieldIsNotATrial() throws {
        let contents = try open(factory.certificate(LicenseFileFactory.Contents(trial: nil), algorithm: .plain), algorithm: .plain)

        #expect(!contents.license.trial)
    }

    @Test func aFileShowsTheProcessSettings() throws {
        let tracked = LicenseFileFactory.Contents(processHeartbeat: #"{"tracked":true,"interval_seconds":300,"grace_seconds":120}"#)
        let untracked = LicenseFileFactory.Contents(processHeartbeat: #"{"tracked":false,"interval_seconds":null,"grace_seconds":null}"#)

        let trackedContents = try open(factory.certificate(tracked, algorithm: .plain), algorithm: .plain)
        let untrackedContents = try open(factory.certificate(untracked, algorithm: .plain), algorithm: .plain)

        #expect(trackedContents.processHeartbeat == LicenseCheck.ProcessHeartbeat(tracked: true, intervalSeconds: 300, graceSeconds: 120))
        #expect(untrackedContents.processHeartbeat == LicenseCheck.ProcessHeartbeat(tracked: false, intervalSeconds: nil, graceSeconds: nil))
    }

    @Test func aFileWithoutTheProcessSettingsOpens() throws {
        let contents = try open(factory.certificate(algorithm: .plain), algorithm: .plain)

        #expect(contents.processHeartbeat == nil)
    }

    @Test func anEncryptedFileForTheLicenseOpensWithoutTheDevice() throws {
        let contents = try open(factory.certificate(algorithm: .encrypted), algorithm: .encrypted)

        #expect(contents.meta.scope == nil)
        #expect(contents.license.id == "lic00000000000001")
    }

    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func aFileForTheDeviceOpensOnTheDevice(algorithm: LicenseFileAlgorithm) throws {
        let certificate = factory.certificate(LicenseFileFactory.deviceContents, algorithm: algorithm, keyFingerprint: device.fingerprint)

        let contents = try open(certificate, algorithm: algorithm, deviceIdentity: device)

        #expect(contents.meta.scope?.fingerprintHash == LicenseFileFactory.sha256Hex(device.fingerprint))
    }

    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func aFileForTheDeviceIsRefusedOnAnotherDevice(algorithm: LicenseFileAlgorithm) throws {
        let certificate = factory.certificate(LicenseFileFactory.deviceContents, algorithm: algorithm, keyFingerprint: device.fingerprint)

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: algorithm, deviceIdentity: Device(fingerprint: "another-device"))
        }
    }

    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func spacesAroundTheFingerprintAreIgnored(algorithm: LicenseFileAlgorithm) throws {
        let certificate = factory.certificate(LicenseFileFactory.deviceContents, algorithm: algorithm, keyFingerprint: device.fingerprint)

        let contents = try open(certificate, algorithm: algorithm, deviceIdentity: Device(fingerprint: "  \(device.fingerprint)\r\n"))

        #expect(contents.meta.scope?.fingerprintHash == LicenseFileFactory.sha256Hex(device.fingerprint))
    }

    // The License API keeps a zero width space, although the character set of Foundation for
    // whitespace contains it.
    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func aZeroWidthSpaceIsAPartOfTheFingerprint(algorithm: LicenseFileAlgorithm) throws {
        let fingerprint = "\u{200B}device-1"
        let contents = LicenseFileFactory.Contents(fingerprintHash: LicenseFileFactory.sha256Hex(fingerprint))
        let certificate = factory.certificate(contents, algorithm: algorithm, keyFingerprint: fingerprint)

        #expect(try open(certificate, algorithm: algorithm, deviceIdentity: Device(fingerprint: fingerprint)).meta.scope != nil)
    }

    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func anErrorOfTheIdentityReachesTheCallerForAFileForTheDevice(algorithm: LicenseFileAlgorithm) throws {
        let certificate = factory.certificate(LicenseFileFactory.deviceContents, algorithm: algorithm, keyFingerprint: device.fingerprint)

        #expect(throws: FailingIdentity.Failure()) {
            try open(certificate, algorithm: algorithm)
        }
    }

    @Test func anEncryptedFileWithAKeyForTheDeviceAndNoScopeIsRefused() throws {
        let certificate = factory.certificate(algorithm: .encrypted, keyFingerprint: device.fingerprint)

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: .encrypted, deviceIdentity: device)
        }
    }

    @Test(arguments: [
        (LicenseFileAlgorithm.plain, LicenseFileAlgorithm.encrypted),
        (.encrypted, .plain),
    ])
    func aFileWithAnotherAlgorithmIsRefused(issued: LicenseFileAlgorithm, expected: LicenseFileAlgorithm) throws {
        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(factory.certificate(algorithm: issued), algorithm: expected)
        }
    }

    @Test func aFileThatNamesAnotherAlgorithmIsRefused() throws {
        let certificate = factory.certificate(algorithm: .plain) { $0.alg = "base64+none" }

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: .plain)
        }
    }

    @Test func aFileOfAnUnknownKeyIsRefused() throws {
        let certificate = factory.certificate(algorithm: .plain) { $0.kid = "anotherkey000001" }

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: .plain)
        }
    }

    @Test func aFileOfAnotherKeyWithTheSameIDIsRefused() throws {
        let certificate = LicenseFileFactory().certificate(algorithm: .plain)

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: .plain)
        }
    }

    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func aChangedFileIsRefused(algorithm: LicenseFileAlgorithm) throws {
        let other = factory.certificate(LicenseFileFactory.Contents(strategy: "keep_access"), algorithm: algorithm)
        let otherEnc = try Self.envelope(of: other)["enc"]!
        let certificate = factory.certificate(algorithm: algorithm) { $0.enc = otherEnc }

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: algorithm)
        }
    }

    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func aFileForAnotherLicenseKeyIsRefused(algorithm: LicenseFileAlgorithm) throws {
        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(factory.certificate(algorithm: algorithm), licenseKey: "ATLAS-OTHER-KEY", algorithm: algorithm, deviceIdentity: device)
        }
    }

    @Test(arguments: [LicenseFileAlgorithm.plain, .encrypted])
    func aLicenseKeyInLowerCaseWithSpacesOpens(algorithm: LicenseFileAlgorithm) throws {
        let licenseKey = "  " + LicenseFileFactory.licenseKey.lowercased() + "\n"

        _ = try open(factory.certificate(algorithm: algorithm), licenseKey: licenseKey, algorithm: algorithm, deviceIdentity: device)
        _ = try open(
            factory.certificate(LicenseFileFactory.deviceContents, algorithm: algorithm, keyFingerprint: LicenseFileFactory.fingerprint),
            licenseKey: licenseKey,
            algorithm: algorithm,
            deviceIdentity: device
        )
    }

    @Test func aFileWithLinesThatEndInCarriageReturnsOpens() throws {
        let certificate = factory.certificate(algorithm: .encrypted, lineEnding: "\r\n")

        #expect(certificate.contains("\r\n"))
        _ = try open(certificate, algorithm: .encrypted)
    }

    @Test(arguments: [
        "",
        "not a license file",
        LicenseFileFactory.wrap("not json"),
        LicenseFileFactory.wrap(#"{"enc":"","sig":"","alg":"base64+ed25519"}"#),
    ])
    func anUnreadableFileIsRefused(certificate: String) throws {
        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: .plain)
        }
    }

    @Test func aSignedFileWithContentsThatAreNotALicenseFileIsRefused() throws {
        let enc = Data("{}".utf8).base64EncodedString()
        let signature = try factory.key.signature(for: Data(("license/" + enc).utf8)).base64EncodedString()
        let certificate = LicenseFileFactory.wrap(#"{"enc":"\#(enc)","sig":"\#(signature)","alg":"base64+ed25519","kid":"\#(LicenseFileFactory.keyID)"}"#)

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try open(certificate, algorithm: .plain)
        }
    }

    @Test func anEmbeddedKeyThatIsNotAnEd25519KeyIsAnInvalidSigningKey() throws {
        #expect(throws: SeatifyError.invalidSigningKey(id: "broken")) {
            try LicenseFile.open(
                factory.certificate(algorithm: .plain),
                licenseKey: LicenseFileFactory.licenseKey,
                signingKeys: factory.signingKeys.merging(["broken": "bm90IGEga2V5"]) { first, _ in first },
                algorithm: .plain,
                deviceIdentity: device
            )
        }
    }

    static func envelope(of certificate: String) throws -> [String: String] {
        let body = certificate.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        let data = try #require(Data(base64Encoded: body))
        return try JSONDecoder().decode([String: String].self, from: data)
    }
}
