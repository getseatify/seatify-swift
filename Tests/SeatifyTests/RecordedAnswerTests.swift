import Foundation
import Testing
@testable import Seatify

// The answers in Fixtures/Recorded come from the local Seatify stack. Fixtures/record.sh records
// them again.
@Suite struct RecordedAnswerTests {
    struct Recording: Decodable {
        struct Request: Decodable {
            struct Body: Decodable {
                struct Device: Decodable {
                    let fingerprint: String
                    let hostname: String?
                }

                struct Process: Decodable {
                    let pid: String
                }

                let key: String?
                let device: Device
                let process: Process?
            }

            let method: String
            let url: URL
            let publishable_key: String?
            let license_key: String?
            let signing_key_id: String
            let nonce: String
            let body: Body?
        }

        struct Response: Decodable {
            let status: Int
            let headers: [String: String]
            let body: String
        }

        let request: Request
        let signing_public_key: String
        let response: Response
        var name = ""

        enum CodingKeys: CodingKey {
            case request, signing_public_key, response
        }

        static func named(_ name: String) throws -> Recording {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Recorded"))
            var recording = try JSONDecoder().decode(Recording.self, from: Data(contentsOf: url))
            recording.name = name
            return recording
        }

        var device: Device {
            get throws {
                let device = try #require(request.body?.device)
                return Device(fingerprint: device.fingerprint, hostname: device.hostname)
            }
        }

        var licenseKey: String {
            get throws { try #require(request.body?.key) }
        }

        var processID: String {
            get throws { try #require(request.body?.process?.pid) }
        }

        func replay() throws -> (LicenseClient, FakeTransport) {
            let signedAt = try #require(ResponseVerifier.parseHTTPDate(response.headers["date"] ?? ""))
            let transport = try replayTransport()
            let client = try LicenseClient(
                publishableKey: try #require(request.publishable_key),
                signingKeyID: request.signing_key_id,
                signingKeys: [request.signing_key_id: signing_public_key],
                baseURL: URL(string: "https://\(request.url.host!)")!,
                deviceIdentity: TestServer.device,
                maximumClockSkew: 300,
                transport: transport,
                makeNonce: { request.nonce },
                now: { signedAt }
            )
            return (client, transport)
        }

        func replayDistribution() throws -> DistributionClient {
            let signedAt = try #require(ResponseVerifier.parseHTTPDate(response.headers["date"] ?? ""))
            return try DistributionClient(
                productID: request.url.pathComponents[3],
                signingKeyID: request.signing_key_id,
                signingKeys: [request.signing_key_id: signing_public_key],
                baseURL: URL(string: "https://\(request.url.host!)")!,
                maximumClockSkew: 300,
                transport: try replayTransport(),
                makeNonce: { request.nonce },
                now: { signedAt }
            )
        }

        private func replayTransport() throws -> FakeTransport {
            let recordedBody = try Self.rawRequestBody(of: self)
            return FakeTransport { sent in
                #expect(sent.value(forHTTPHeaderField: "Seatify-License-Key") == request.license_key)
                #expect(sent.httpMethod == request.method)
                #expect(sent.url == request.url)
                let sentBody = try Self.canonicalJSON(sent.httpBody)
                #expect(sentBody == recordedBody)
                return (
                    Data(response.body.utf8),
                    HTTPURLResponse(url: sent.url!, statusCode: response.status, httpVersion: "HTTP/2", headerFields: response.headers)!
                )
            }
        }

        static func rawRequestBody(of recording: Recording) throws -> Data? {
            let url = try #require(Bundle.module.url(forResource: recording.name, withExtension: "json", subdirectory: "Recorded"))
            let file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let request = try #require(file["request"] as? [String: Any])
            guard var body = request["body"] as? [String: Any] else { return nil }
            // Some answers were recorded when the License API named the user customer. The signature
            // does not cover the request body, so these answers still verify.
            if let customer = body.removeValue(forKey: "customer") {
                body["user"] = customer
            }
            return try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        }

        static func canonicalJSON(_ data: Data?) throws -> Data? {
            guard let data else { return nil }
            return try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: .sortedKeys)
        }
    }

    @Test func aRecordedPingVerifies() async throws {
        let (client, _) = try Recording.named("ping-200").replay()

        let ping = try await client.ping()

        #expect(ping.product == Ping.Product(id: "y7gpv08uebd0aqsn", name: "Atlas Server", code: "ATLAS"))
    }

    @Test func aRecordedPingWithAnotherNonceIsRefused() async throws {
        let recording = try Recording.named("ping-200")
        let (client, _) = try recording.replay()
        let replayed = try LicenseClient(
            publishableKey: try #require(recording.request.publishable_key),
            signingKeyID: recording.request.signing_key_id,
            signingKeys: [recording.request.signing_key_id: recording.signing_public_key],
            baseURL: client.baseURL,
            deviceIdentity: TestServer.device,
            maximumClockSkew: nil,
            transport: client.transport,
            makeNonce: { "another-nonce" },
            now: { Date() }
        )

        await #expect(throws: SeatifyError.invalidSignature) {
            try await replayed.ping()
        }
    }

    @Test func aRecordedUnknownSigningKeyIsAnInvalidRequest() async throws {
        let (client, _) = try Recording.named("ping-400-unknown-signing-key").replay()

        await #expect(throws: SeatifyError.invalidRequest(message: "The signing key is not known.", fields: [:])) {
            try await client.ping()
        }
    }

    @Test func aRecordedUnknownPublishableKeyIsAnInvalidPublishableKey() async throws {
        let (client, _) = try Recording.named("ping-401").replay()

        await #expect(throws: SeatifyError.invalidPublishableKey(message: "The publishable key is not valid.")) {
            try await client.ping()
        }
    }

    @Test func aRecordedClaimVerifies() async throws {
        let recording = try Recording.named("claim-200")
        let (client, _) = try recording.replay()

        let check = try await client.claim(
            licenseKey: recording.licenseKey,
            user: LicenseUser(externalRef: "scratch-swift-sdk", email: "scratch-swift-sdk@example.com"),
            device: recording.device
        )

        #expect(check.valid)
        #expect(check.status == .active)
        #expect(check.license?.name == "ATLAS Annual Subscription #0017")
        #expect(check.license?.expiresAt == LicenseClient.parseRFC3339("2027-02-19T00:00:00Z"))
        #expect(check.entitlements.map(\.code) == ["API_ACCESS", "BATCH", "CLOUD_SYNC", "PRIORITY_SUPPORT"])
        #expect(check.limits?.maxSeats == 5)
        #expect(check.device?.expiresAt == nil)
        #expect(check.device?.id.isEmpty == false)
    }

    @Test func aRecordedValidationVerifies() async throws {
        let recording = try Recording.named("validate-200")
        let (client, _) = try recording.replay()

        let check = try await client.validate(licenseKey: recording.licenseKey, device: recording.device)

        #expect(check.valid)
        #expect(check.reason == nil)
    }

    @Test func aRecordedUnknownKeyVerifies() async throws {
        let recording = try Recording.named("validate-200-license-not-found")
        let (client, _) = try recording.replay()

        let check = try await client.validate(licenseKey: recording.licenseKey, device: recording.device)

        #expect(!check.valid)
        #expect(check.reason == .licenseNotFound)
        #expect(check.license == nil)
    }

    @Test func aRecordedHeartbeatVerifies() async throws {
        let recording = try Recording.named("heartbeat-200-not-required")
        let (client, _) = try recording.replay()

        let check = try await client.heartbeat(licenseKey: recording.licenseKey, device: recording.device)

        #expect(!check.valid)
        #expect(check.reason == .heartbeatNotRequired)
        #expect(check.status == .active)
    }

    @Test(arguments: [
        ("release-200", LicenseReleaseExpectation(released: true, reason: nil)),
        ("release-200-not-claimed", LicenseReleaseExpectation(released: false, reason: .notClaimed)),
    ])
    func aRecordedReleaseVerifies(name: String, expected: LicenseReleaseExpectation) async throws {
        let recording = try Recording.named(name)
        let (client, _) = try recording.replay()

        let release = try await client.release(licenseKey: recording.licenseKey, device: recording.device)

        #expect(release.released == expected.released)
        #expect(release.reason == expected.reason)
    }

    @Test(arguments: [
        ("check-out-200-offline-validation-not-enabled", LicenseReason.offlineValidationNotEnabled),
        ("check-out-200-not-claimed", .notClaimed),
    ])
    func aRecordedRefusedCheckOutVerifies(name: String, reason: LicenseReason) async throws {
        let recording = try Recording.named(name)
        let (client, _) = try recording.replay()

        let checkOut = try await client.checkOut(licenseKey: recording.licenseKey, device: recording.device)

        #expect(!checkOut.valid)
        #expect(checkOut.reason == reason)
        #expect(checkOut.licenseFile == nil)
    }

    @Test(arguments: [
        ("check-out-200-plain", LicenseFileAlgorithm.plain, "ATLAS Perpetual Desktop #0016"),
        ("check-out-200-encrypted", .encrypted, "CIRRUS Node Locked Pro #0276"),
    ])
    func aRecordedLicenseFileOpensOnTheDeviceOfTheCheckOut(name: String, algorithm: LicenseFileAlgorithm, licenseName: String) async throws {
        let recording = try Recording.named(name)
        let (client, _) = try recording.replay()

        let checkOut = try await client.checkOut(licenseKey: recording.licenseKey, device: recording.device)
        let certificate = try #require(checkOut.licenseFile)
        let contents = try LicenseFile.open(
            certificate,
            licenseKey: recording.licenseKey,
            signingKeys: [recording.request.signing_key_id: recording.signing_public_key],
            algorithm: algorithm,
            deviceIdentity: recording.device
        )
        let check = try contents.check(now: checkOut.signedAt, latestSeenAt: checkOut.signedAt)

        #expect(checkOut.valid)
        #expect(contents.license.name == licenseName)
        #expect(contents.meta.issuedAt == checkOut.issuedAt)
        #expect(contents.meta.expiresAt == checkOut.expiresAt)
        #expect(contents.meta.ttl == checkOut.ttl)
        #expect(contents.meta.scope?.fingerprintHash == LicenseFileFactory.sha256Hex(try recording.device.fingerprint))
        #expect(check.valid)
        #expect(check.status == .active)

        #expect(throws: SeatifyError.invalidLicenseFile) {
            try LicenseFile.open(
                certificate,
                licenseKey: recording.licenseKey,
                signingKeys: [recording.request.signing_key_id: recording.signing_public_key],
                algorithm: algorithm,
                deviceIdentity: Device(fingerprint: "another-device")
            )
        }
    }
}

extension RecordedAnswerTests {
    @Test func aRecordedSpawnVerifies() async throws {
        let recording = try Recording.named("spawn-200")
        let (client, _) = try recording.replay()

        let check = try await client.spawnProcess(licenseKey: recording.licenseKey, processID: recording.processID, device: recording.device)

        #expect(check.valid)
        #expect(check.license?.name == "CIRRUS Team Floating Devices #0007")
        #expect(check.process?.pid == "1001")
        #expect(check.process?.id.isEmpty == false)
        #expect(check.process?.expiresAt == LicenseClient.parseRFC3339("2026-12-16T15:18:11Z"))
        #expect(check.limits?.maxProcesses == 4)
        #expect(check.processHeartbeat == LicenseCheck.ProcessHeartbeat(tracked: true, intervalSeconds: 300, graceSeconds: 120))
    }

    @Test func aRecordedSpawnOnAFullDeviceVerifies() async throws {
        let recording = try Recording.named("spawn-200-process-limit-reached")
        let (client, _) = try recording.replay()

        let check = try await client.spawnProcess(licenseKey: recording.licenseKey, processID: recording.processID, device: recording.device)

        #expect(!check.valid)
        #expect(check.reason == .processLimitReached)
        #expect(check.process == nil)
        #expect(check.device?.id.isEmpty == false)
    }

    @Test func aRecordedProcessHeartbeatVerifies() async throws {
        let spawnRecording = try Recording.named("spawn-200")
        let (spawnClient, _) = try spawnRecording.replay()
        let spawn = try await spawnClient.spawnProcess(
            licenseKey: spawnRecording.licenseKey,
            processID: spawnRecording.processID,
            device: spawnRecording.device
        )
        let recording = try Recording.named("process-heartbeat-200")
        let (client, _) = try recording.replay()

        let check = try await client.processHeartbeat(licenseKey: recording.licenseKey, processID: recording.processID, device: recording.device)

        #expect(check.valid)
        #expect(check.entitlements.isEmpty)
        #expect(check.process?.id == spawn.process?.id)
        #expect(try #require(check.process?.expiresAt) >= (try #require(spawn.process?.expiresAt)))
    }

    @Test func aRecordedProcessHeartbeatAfterTheExitVerifies() async throws {
        let recording = try Recording.named("process-heartbeat-200-process-not-spawned")
        let (client, _) = try recording.replay()

        let check = try await client.processHeartbeat(licenseKey: recording.licenseKey, processID: recording.processID, device: recording.device)

        #expect(!check.valid)
        #expect(check.reason == .processNotSpawned)
        #expect(check.process == nil)
    }

    @Test(arguments: [
        ("exit-200", true, nil),
        ("exit-200-process-not-spawned", false, LicenseReason.processNotSpawned),
    ])
    func aRecordedExitVerifies(name: String, exited: Bool, reason: LicenseReason?) async throws {
        let recording = try Recording.named(name)
        let (client, _) = try recording.replay()

        let exit = try await client.exitProcess(licenseKey: recording.licenseKey, processID: recording.processID, device: recording.device)

        #expect(exit.exited == exited)
        #expect(exit.reason == reason)
    }

    @Test func aRecordedUpdateVerifiesWithBuildMetadataInTheVersion() async throws {
        let recording = try Recording.named("update-200")
        let client = try recording.replayDistribution()

        let check = try await client.checkForUpdate(
            version: "1.0.0+build.7",
            licenseKey: recording.request.license_key,
            platform: .darwin,
            arch: .arm64
        )

        #expect(check.valid)
        #expect(check.current == "1.0.0+build.7")
        let update = try #require(check.update)
        #expect(update.version == "1.2.0")
        #expect(update.channel == .stable)
        #expect(update.artifacts.count == 3)
        let artifact = try #require(update.artifact)
        #expect(artifact.filename == "ATLAS-1.2.0-universal.dmg")
        #expect(artifact.platform == .darwin)
        #expect(artifact.arch == .universal)
        #expect(artifact.signingKeyID == recording.request.signing_key_id)
    }

    // Fixtures/record-distribution.sh downloads the file of the recorded update into
    // update-200-artifact.bin.
    @Test func theFileOfARecordedUpdateVerifies() async throws {
        let recording = try Recording.named("update-200")
        let client = try recording.replayDistribution()
        let check = try await client.checkForUpdate(
            version: "1.0.0+build.7",
            licenseKey: recording.request.license_key,
            platform: .darwin,
            arch: .arm64
        )
        let artifact = try #require(check.update?.artifact)
        let file = try #require(Bundle.module.url(forResource: "update-200-artifact", withExtension: "bin", subdirectory: "Recorded"))

        try await client.verify(artifact, fileAt: file)

        let otherFile = try #require(check.update?.artifacts.first { $0 != artifact })
        await #expect(throws: SeatifyError.invalidArtifact) {
            try await client.verify(otherFile, fileAt: file)
        }
    }

    @Test func aRecordedCheckWithoutAnUpdateVerifies() async throws {
        let client = try Recording.named("update-200-no-update").replayDistribution()

        let check = try await client.checkForUpdate(version: "99.0.0", platform: .darwin, arch: .arm64)

        #expect(check.valid)
        #expect(check.update == nil)
    }

    @Test func aRecordedLicenseOfAnotherProductIsRefused() async throws {
        let recording = try Recording.named("update-200-product-mismatch")
        let client = try recording.replayDistribution()

        let check = try await client.checkForUpdate(
            version: "1.0.0",
            licenseKey: recording.request.license_key,
            platform: .darwin,
            arch: .arm64
        )

        #expect(!check.valid)
        #expect(check.reason == .productMismatch)
        #expect(check.update == nil)
    }

    @Test(arguments: [
        ("update-401", SeatifyError.invalidLicenseKey(message: "The license key is not valid.")),
        ("update-404", .productNotFound),
    ])
    func aRecordedErrorThrowsItsCase(name: String, expected: SeatifyError) async throws {
        let recording = try Recording.named(name)
        let client = try recording.replayDistribution()

        await #expect(throws: expected) {
            try await client.checkForUpdate(
                version: "1.0.0",
                licenseKey: recording.request.license_key,
                platform: .darwin,
                arch: .arm64
            )
        }
    }
}

// The answers of a trial come from Fixtures/record-trials.sh.
extension RecordedAnswerTests {
    @Test func aRecordedTrialStartVerifiesAndASecondStartAnswersTheSameTrial() async throws {
        let recording = try Recording.named("start-trial-200")
        let (client, _) = try recording.replay()
        let start = try await client.startTrial(
            user: LicenseUser(externalRef: "scratch-swift-sdk-trial", email: "scratch-swift-sdk-trial@example.com"),
            device: recording.device
        )
        let againRecording = try Recording.named("start-trial-200-again")
        let (againClient, _) = try againRecording.replay()

        let again = try await againClient.startTrial(device: againRecording.device)

        let key = try #require(start.licenseKey)
        #expect(key.hasPrefix("TRIAL-"))
        #expect(start.check.valid)
        #expect(start.check.license?.trial == true)
        #expect(start.check.limits?.maxDevices == 1)
        #expect(start.check.device?.id.isEmpty == false)
        let license = try #require(start.check.license)
        let expiresAt = try #require(license.expiresAt)
        let activatedAt = try #require(license.activatedAt)
        #expect(expiresAt.timeIntervalSince(activatedAt) == 14 * 24 * 60 * 60)
        #expect(again.licenseKey == key)
        #expect(again.check.license == start.check.license)
        #expect(again.check.device == start.check.device)
    }

    @Test func aRecordedValidationOfATrialShowsTheTrial() async throws {
        let recording = try Recording.named("validate-200-trial")
        let (client, _) = try recording.replay()

        let check = try await client.validate(licenseKey: recording.licenseKey, device: recording.device)

        #expect(check.valid)
        #expect(check.license?.trial == true)
    }

    @Test func aRecordedLicenseFileOfATrialShowsTheTrial() async throws {
        let recording = try Recording.named("check-out-200-trial")
        let (client, _) = try recording.replay()

        let checkOut = try await client.checkOut(licenseKey: recording.licenseKey, device: recording.device)
        let contents = try LicenseFile.open(
            try #require(checkOut.licenseFile),
            licenseKey: recording.licenseKey,
            signingKeys: [recording.request.signing_key_id: recording.signing_public_key],
            algorithm: .plain,
            deviceIdentity: recording.device
        )

        #expect(contents.license.trial)
        #expect(contents.license.status == .active)
        #expect(contents.meta.scope?.fingerprintHash == LicenseFileFactory.sha256Hex(try recording.device.fingerprint))
    }

    @Test func aRecordedReleaseOfATrialIsRefused() async throws {
        let recording = try Recording.named("release-200-release-not-allowed")
        let (client, _) = try recording.replay()

        let release = try await client.release(licenseKey: recording.licenseKey, device: recording.device)

        #expect(!release.released)
        #expect(release.reason == .releaseNotAllowed)
    }

    @Test func aRecordedStartOfAnEndedTrialHasTheKeyAndTheReason() async throws {
        let recording = try Recording.named("start-trial-200-expired")
        let (client, _) = try recording.replay()

        let start = try await client.startTrial(device: recording.device)

        #expect(start.licenseKey?.hasPrefix("TRIAL-") == true)
        #expect(!start.check.valid)
        #expect(start.check.reason == .expired)
        #expect(start.check.status == .expired)
        #expect(start.check.expired)
        #expect(start.check.license?.trial == true)
    }

    @Test func aRecordedStartForAProductWithoutATrialIsRefused() async throws {
        let recording = try Recording.named("start-trial-200-trial-not-enabled")
        let (client, _) = try recording.replay()

        let start = try await client.startTrial(device: recording.device)

        #expect(start.licenseKey == nil)
        #expect(!start.check.valid)
        #expect(start.check.reason == .trialNotEnabled)
        #expect(start.check.license == nil)
    }
}

struct LicenseReleaseExpectation: Sendable {
    let released: Bool
    let reason: LicenseReason?
}
