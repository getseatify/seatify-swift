import Foundation
import Testing
@testable import Seatify

@Suite struct LicenseEndpointTests {
    let server = TestServer()

    enum Endpoint: String, CaseIterable, Sendable {
        case claim, validate, heartbeat, release
        case checkOut = "check-out"

        func call(_ client: LicenseClient, licenseKey: String = "ATLAS-KEY", device: Device? = nil) async throws {
            switch self {
            case .claim: _ = try await client.claim(licenseKey: licenseKey, device: device)
            case .validate: _ = try await client.validate(licenseKey: licenseKey, device: device)
            case .heartbeat: _ = try await client.heartbeat(licenseKey: licenseKey, device: device)
            case .release: _ = try await client.release(licenseKey: licenseKey, device: device)
            case .checkOut: _ = try await client.checkOut(licenseKey: licenseKey, device: device)
            }
        }

        var answer: String {
            switch self {
            case .release: releasedBody
            case .checkOut: checkedOutBody
            default: validBody
            }
        }
    }

    static func json(of request: URLRequest) throws -> [String: Any] {
        let body = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test(arguments: Endpoint.allCases)
    func anEndpointPostsTheKeyAndTheDeviceOfTheIdentity(endpoint: Endpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        try await endpoint.call(server.client(transport: transport))

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://license.seatify.test/v1/licenses/\(endpoint.rawValue)")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Seatify-Publishable-Key") == "sfy_pk_test")
        #expect(request.value(forHTTPHeaderField: "Seatify-Nonce") == TestServer.nonce)

        let json = try Self.json(of: request)
        #expect(json["key"] as? String == "ATLAS-KEY")
        #expect(json["device"] as? [String: String] == ["fingerprint": "test-fingerprint", "hostname": "test-mac"])
        #expect(json["user"] == nil)
        #expect(json["process"] == nil)
    }

    @Test(arguments: Endpoint.allCases)
    func aDeviceOfTheCallIsSentInsteadOfTheIdentity(endpoint: Endpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        try await endpoint.call(server.client(transport: transport), device: Device(fingerprint: "other"))

        let json = try Self.json(of: try #require(transport.requests.first))
        #expect(json["device"] as? [String: String] == ["fingerprint": "other"])
    }

    @Test(arguments: Endpoint.allCases)
    func anErrorOfTheIdentityReachesTheCallerAndNoRequestIsSent(endpoint: Endpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        let client = try LicenseClient(
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: [TestServer.keyID: server.publicKey],
            baseURL: TestServer.baseURL,
            deviceIdentity: FailingIdentity(),
            maximumClockSkew: 300,
            transport: transport,
            makeNonce: { TestServer.nonce },
            now: { TestServer.now }
        )

        await #expect(throws: FailingIdentity.Failure()) {
            try await endpoint.call(client)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test(arguments: Endpoint.allCases)
    func anAnswerWithAnotherPathIsRefused(endpoint: Endpoint) async throws {
        let other = endpoint == .validate ? "claim" : "validate"
        let transport = server.transport(body: endpoint.answer) { $0.requestTarget = "/v1/licenses/\(other)" }

        await #expect(throws: SeatifyError.invalidSignature) {
            try await endpoint.call(server.client(transport: transport))
        }
    }

    @Test func aClaimSendsTheUserWithTheFieldsThatAreSet() async throws {
        let transport = server.transport(body: validBody)
        let client = try server.client(transport: transport)

        _ = try await client.claim(licenseKey: "ATLAS-KEY", user: LicenseUser(externalRef: "user-42", email: "ada@example.com", lastName: "Lovelace"))

        let json = try Self.json(of: try #require(transport.requests.first))
        #expect(json["user"] as? [String: String] == ["external_ref": "user-42", "email": "ada@example.com", "last_name": "Lovelace"])
        #expect(json["customer"] == nil)
    }

    @Test func aValidAnswerHasEveryObject() async throws {
        let check = try await server.client(transport: server.transport(body: validBody)).validate(licenseKey: "ATLAS-KEY")

        #expect(check.valid)
        #expect(check.status == .active)
        #expect(!check.expired)
        #expect(check.reason == nil)
        #expect(check.license?.id == "lic00000000000001")
        #expect(check.license?.name == "CIRRUS Team Floating Devices #0007")
        #expect(check.license?.expiresAt == LicenseClient.parseRFC3339("2026-12-20T00:00:00Z"))
        #expect(check.license?.activatedAt == LicenseClient.parseRFC3339("2026-01-22T01:50:56Z"))
        #expect(check.entitlements.map(\.code) == ["API_ACCESS", "EXPORT_4K"])
        #expect(check.entitlements.first?.name == "API Access")
        #expect(check.limits?.maxDevices == 50)
        #expect(check.limits?.maxSeats == nil)
        #expect(check.limits?.maxProcesses == 4)
        #expect(check.device?.id == "dev00000000000001")
        #expect(check.device?.expiresAt == LicenseClient.parseRFC3339("2026-09-26T13:44:45.123456789Z"))
        #expect(check.heartbeat?.required == true)
        #expect(check.heartbeat?.intervalSeconds == 3600)
        #expect(check.heartbeat?.graceSeconds == 1800)
        #expect(check.process == nil)
        #expect(check.processHeartbeat?.tracked == true)
        #expect(check.processHeartbeat?.intervalSeconds == 300)
        #expect(check.processHeartbeat?.graceSeconds == nil)
        #expect(check.signedAt == TestServer.now)
    }

    @Test func aCheckOutReturnsTheLicenseFile() async throws {
        let checkOut = try await server.client(transport: server.transport(body: checkedOutBody)).checkOut(licenseKey: "ATLAS-KEY")

        #expect(checkOut.valid)
        #expect(checkOut.reason == nil)
        #expect(checkOut.licenseFile == "-----BEGIN SEATIFY LICENSE FILE-----\neyJlbmMiOiIifQ==\n-----END SEATIFY LICENSE FILE-----")
        #expect(checkOut.issuedAt == LicenseClient.parseRFC3339("2027-01-15T08:00:00Z"))
        #expect(checkOut.expiresAt == LicenseClient.parseRFC3339("2027-02-14T08:00:00Z"))
        #expect(checkOut.ttl == 2592000)
        #expect(checkOut.signedAt == TestServer.now)
    }

    @Test func aRefusedCheckOutHasOnlyTheReason() async throws {
        let checkOut = try await server.client(transport: server.transport(body: checkOutRefusedBody)).checkOut(licenseKey: "ATLAS-KEY")

        #expect(!checkOut.valid)
        #expect(checkOut.reason == .offlineValidationNotEnabled)
        #expect(checkOut.licenseFile == nil)
        #expect(checkOut.issuedAt == nil)
        #expect(checkOut.expiresAt == nil)
        #expect(checkOut.ttl == nil)
    }

    @Test func anUnknownKeyHasOnlyTheReason() async throws {
        let check = try await server.client(transport: server.transport(body: licenseNotFoundBody)).validate(licenseKey: "ATLAS-KEY")

        #expect(!check.valid)
        #expect(check.reason == .licenseNotFound)
        #expect(check.status == nil)
        #expect(check.license == nil)
        #expect(check.entitlements.isEmpty)
        #expect(check.limits == nil)
        #expect(check.device == nil)
        #expect(check.heartbeat == nil)
        #expect(check.processHeartbeat == nil)
    }

    @Test func aSuspendedLicenseHasItsStatusAndNoDevice() async throws {
        let check = try await server.client(transport: server.transport(body: suspendedBody)).claim(licenseKey: "ATLAS-KEY")

        #expect(!check.valid)
        #expect(check.reason == .suspended)
        #expect(check.status == .suspended)
        #expect(check.license?.name == nil)
        #expect(check.license?.expiresAt == nil)
        #expect(check.entitlements.isEmpty)
        #expect(check.device == nil)
        #expect(check.heartbeat?.required == false)
    }

    @Test func aNewStatusAndANewReasonAreKeptAsUnknown() async throws {
        let body = suspendedBody
            .replacingOccurrences(of: #""status":"suspended""#, with: #""status":"archived""#)
            .replacingOccurrences(of: #""reason":"suspended""#, with: #""reason":"archived""#)
        let check = try await server.client(transport: server.transport(body: body)).validate(licenseKey: "ATLAS-KEY")

        #expect(check.status == .unknown("archived"))
        #expect(check.reason == .unknown("archived"))
    }

    @Test func aDateThatIsNotRFC3339IsUnreadable() async throws {
        let body = validBody.replacingOccurrences(of: "2026-12-20T00:00:00Z", with: "20 December 2026")

        await #expect(throws: SeatifyError.unreadableAnswer) {
            try await server.client(transport: server.transport(body: body)).validate(licenseKey: "ATLAS-KEY")
        }
    }

    @Test func anAnswerWithoutTheTrialFieldIsNotATrial() async throws {
        let check = try await server.client(transport: server.transport(body: validBody)).validate(licenseKey: "ATLAS-KEY")

        #expect(check.license?.trial == false)
    }

    @Test func aTrialStartPostsTheDeviceOfTheIdentityAndNoKey() async throws {
        let transport = server.transport(body: trialStartedBody)
        _ = try await server.client(transport: transport).startTrial()

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://license.seatify.test/v1/licenses/start-trial")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Seatify-Publishable-Key") == "sfy_pk_test")

        let json = try Self.json(of: request)
        #expect(json.keys.sorted() == ["device"])
        #expect(json["device"] as? [String: String] == ["fingerprint": "test-fingerprint", "hostname": "test-mac"])
    }

    @Test func aTrialStartSendsTheUserAndTheDeviceOfTheCall() async throws {
        let transport = server.transport(body: trialStartedBody)

        _ = try await server.client(transport: transport).startTrial(
            user: LicenseUser(externalRef: "user-42", email: "ada@example.com"),
            device: Device(fingerprint: "other")
        )

        let json = try Self.json(of: try #require(transport.requests.first))
        #expect(json["user"] as? [String: String] == ["external_ref": "user-42", "email": "ada@example.com"])
        #expect(json["customer"] == nil)
        #expect(json["device"] as? [String: String] == ["fingerprint": "other"])
    }

    @Test func anErrorOfTheIdentityStopsTheTrialStart() async throws {
        let transport = server.transport(body: trialStartedBody)
        let client = try LicenseClient(
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: [TestServer.keyID: server.publicKey],
            baseURL: TestServer.baseURL,
            deviceIdentity: FailingIdentity(),
            maximumClockSkew: 300,
            transport: transport,
            makeNonce: { TestServer.nonce },
            now: { TestServer.now }
        )

        await #expect(throws: FailingIdentity.Failure()) {
            try await client.startTrial()
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func aStartedTrialHasTheKeyAndTheCheck() async throws {
        let start = try await server.client(transport: server.transport(body: trialStartedBody)).startTrial()

        #expect(start.licenseKey == "TRIAL-7AB34-BAMJ7-SB9H4-QXJTT")
        #expect(start.check.valid)
        #expect(start.check.reason == nil)
        #expect(start.check.status == .active)
        #expect(start.check.license?.trial == true)
        #expect(start.check.license?.expiresAt == LicenseClient.parseRFC3339("2027-01-29T08:00:00Z"))
        #expect(start.check.limits?.maxDevices == 1)
        #expect(start.check.device?.id == "dev00000000000001")
        #expect(start.check.heartbeat?.required == false)
        #expect(start.check.signedAt == TestServer.now)
    }

    @Test func anEndedTrialHasTheKeyAndTheReason() async throws {
        let body = trialStartedBody
            .replacingOccurrences(of: #""valid":true,"status":"active","expired":false,"reason":null"#, with: #""valid":false,"status":"expired","expired":true,"reason":"expired""#)
            .replacingOccurrences(of: #""device":{"id":"dev00000000000001","expires_at":null}"#, with: #""device":null"#)
        let start = try await server.client(transport: server.transport(body: body)).startTrial()

        #expect(start.licenseKey == "TRIAL-7AB34-BAMJ7-SB9H4-QXJTT")
        #expect(!start.check.valid)
        #expect(start.check.reason == .expired)
        #expect(start.check.status == .expired)
        #expect(start.check.license?.trial == true)
    }

    @Test(arguments: [LicenseReason.trialNotEnabled, .trialLimitReached])
    func aRefusedTrialStartHasNoKeyAndNoLicense(reason: LicenseReason) async throws {
        let body = trialRefusedBody.replacingOccurrences(of: "trial_not_enabled", with: reason.rawValue)
        let start = try await server.client(transport: server.transport(body: body)).startTrial()

        #expect(start.licenseKey == nil)
        #expect(!start.check.valid)
        #expect(start.check.reason == reason)
        #expect(start.check.status == nil)
        #expect(start.check.license == nil)
        #expect(start.check.limits == nil)
    }

    @Test func aReleaseReturnsTheResult() async throws {
        let released = try await server.client(transport: server.transport(body: releasedBody)).release(licenseKey: "ATLAS-KEY")
        #expect(released == LicenseRelease(released: true, reason: nil, signedAt: TestServer.now))

        let refused = try await server.client(transport: server.transport(body: #"{"released":false,"reason":"not_claimed"}"#)).release(licenseKey: "ATLAS-KEY")
        #expect(refused == LicenseRelease(released: false, reason: .notClaimed, signedAt: TestServer.now))
    }

    @Test(arguments: [
        "license_not_found", "product_mismatch", "suspended", "expired", "device_required", "customer_required",
        "device_limit_reached", "seat_limit_reached", "not_claimed", "heartbeat_not_required",
        "offline_validation_not_enabled", "process_tracking_not_enabled", "process_limit_reached", "process_not_spawned",
        "trial_not_enabled", "trial_limit_reached", "release_not_allowed",
    ])
    func everyReasonOfTheAPIHasItsOwnCase(rawValue: String) {
        let reason = LicenseReason(rawValue: rawValue)

        #expect(reason != .unknown(rawValue))
        #expect(reason.rawValue == rawValue)
    }

    @Test(arguments: ["active", "grace", "expired", "suspended"])
    func everyStatusOfTheAPIHasItsOwnCase(rawValue: String) {
        let status = LicenseStatus(rawValue: rawValue)

        #expect(status != .unknown(rawValue))
        #expect(status.rawValue == rawValue)
    }
}

let validBody = #"""
{"valid":true,"status":"active","expired":false,"reason":null,"license":{"id":"lic00000000000001","name":"CIRRUS Team Floating Devices #0007","expires_at":"2026-12-20T00:00:00Z","activated_at":"2026-01-22T01:50:56Z"},"entitlements":[{"code":"API_ACCESS","name":"API Access"},{"code":"EXPORT_4K","name":"4K Export"}],"limits":{"max_devices":50,"max_seats":null,"max_processes":4},"device":{"id":"dev00000000000001","expires_at":"2026-09-26T13:44:45.123456789Z"},"heartbeat":{"required":true,"interval_seconds":3600,"grace_seconds":1800},"process":null,"process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":null}}
"""#

let licenseNotFoundBody = #"""
{"valid":false,"status":null,"expired":false,"reason":"license_not_found","license":null,"entitlements":[],"limits":null,"device":null,"heartbeat":null,"process":null,"process_heartbeat":null}
"""#

let suspendedBody = #"""
{"valid":false,"status":"suspended","expired":false,"reason":"suspended","license":{"id":"lic00000000000001","name":null,"expires_at":null,"activated_at":null},"entitlements":[],"limits":{"max_devices":null,"max_seats":null,"max_processes":null},"device":null,"heartbeat":{"required":false,"interval_seconds":null,"grace_seconds":null},"process":null,"process_heartbeat":{"tracked":false,"interval_seconds":null,"grace_seconds":null}}
"""#

let releasedBody = #"{"released":true,"reason":null}"#

let trialStartedBody = #"""
{"valid":true,"status":"active","expired":false,"reason":null,"license":{"id":"lic00000000000001","name":null,"expires_at":"2027-01-29T08:00:00Z","activated_at":"2027-01-15T08:00:00Z","trial":true},"entitlements":[{"code":"EXPORT_4K","name":"4K Export"}],"limits":{"max_devices":1,"max_seats":null,"max_processes":null},"device":{"id":"dev00000000000001","expires_at":null},"heartbeat":{"required":false,"interval_seconds":null,"grace_seconds":null},"process":null,"process_heartbeat":{"tracked":false,"interval_seconds":null,"grace_seconds":null},"key":"TRIAL-7AB34-BAMJ7-SB9H4-QXJTT"}
"""#

let trialRefusedBody = #"""
{"valid":false,"status":null,"expired":false,"reason":"trial_not_enabled","license":null,"entitlements":[],"limits":null,"device":null,"heartbeat":null,"process":null,"process_heartbeat":null,"key":null}
"""#

let checkedOutBody = #"""
{"valid":true,"reason":null,"certificate":"-----BEGIN SEATIFY LICENSE FILE-----\neyJlbmMiOiIifQ==\n-----END SEATIFY LICENSE FILE-----","issued":"2027-01-15T08:00:00Z","expires_at":"2027-02-14T08:00:00Z","ttl":2592000}
"""#

let checkOutRefusedBody = #"{"valid":false,"reason":"offline_validation_not_enabled","certificate":null,"issued":null,"expires_at":null,"ttl":null}"#
