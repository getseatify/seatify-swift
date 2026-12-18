import Foundation
import Testing
@testable import Seatify

@Suite struct ProcessEndpointTests {
    let server = TestServer()

    enum Endpoint: String, CaseIterable, Sendable {
        case spawn, heartbeat, exit

        func call(_ client: LicenseClient, processID: String? = nil, device: Device? = nil) async throws {
            switch (self, processID) {
            case (.spawn, nil): _ = try await client.spawnProcess(licenseKey: "CIRRUS-KEY", device: device)
            case (.spawn, let id?): _ = try await client.spawnProcess(licenseKey: "CIRRUS-KEY", processID: id, device: device)
            case (.heartbeat, nil): _ = try await client.processHeartbeat(licenseKey: "CIRRUS-KEY", device: device)
            case (.heartbeat, let id?): _ = try await client.processHeartbeat(licenseKey: "CIRRUS-KEY", processID: id, device: device)
            case (.exit, nil): _ = try await client.exitProcess(licenseKey: "CIRRUS-KEY", device: device)
            case (.exit, let id?): _ = try await client.exitProcess(licenseKey: "CIRRUS-KEY", processID: id, device: device)
            }
        }

        var answer: String {
            self == .exit ? exitedBody : spawnedBody
        }
    }

    @Test(arguments: Endpoint.allCases)
    func anEndpointPostsTheKeyTheDeviceAndTheProcess(endpoint: Endpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        try await endpoint.call(server.client(transport: transport), processID: "4242")

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://license.seatify.test/v1/processes/\(endpoint.rawValue)")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Seatify-Publishable-Key") == "sfy_pk_test")
        #expect(request.value(forHTTPHeaderField: "Seatify-Nonce") == TestServer.nonce)

        let json = try LicenseEndpointTests.json(of: request)
        #expect(json["key"] as? String == "CIRRUS-KEY")
        #expect(json["device"] as? [String: String] == ["fingerprint": "test-fingerprint", "hostname": "test-mac"])
        #expect(json["process"] as? [String: String] == ["pid": "4242"])
        #expect(json["customer"] == nil)
    }

    @Test(arguments: Endpoint.allCases)
    func theProcessIDDefaultsToTheIDFromTheOperatingSystem(endpoint: Endpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        try await endpoint.call(server.client(transport: transport))

        let json = try LicenseEndpointTests.json(of: try #require(transport.requests.first))
        #expect(json["process"] as? [String: String] == ["pid": String(getpid())])
    }

    @Test(arguments: Endpoint.allCases)
    func aDeviceOfTheCallIsSentInsteadOfTheIdentity(endpoint: Endpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        try await endpoint.call(server.client(transport: transport), device: Device(fingerprint: "other"))

        let json = try LicenseEndpointTests.json(of: try #require(transport.requests.first))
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
        let other = endpoint == .spawn ? "exit" : "spawn"
        let transport = server.transport(body: endpoint.answer) { $0.requestTarget = "/v1/processes/\(other)" }

        await #expect(throws: SeatifyError.invalidSignature) {
            try await endpoint.call(server.client(transport: transport))
        }
    }

    @Test func aSpawnReturnsTheProcess() async throws {
        let check = try await server.client(transport: server.transport(body: spawnedBody)).spawnProcess(licenseKey: "CIRRUS-KEY", processID: "4242")

        #expect(check.valid)
        #expect(check.reason == nil)
        #expect(check.process == LicenseCheck.ProcessBinding(
            id: "prc00000000000001",
            pid: "4242",
            expiresAt: try #require(LicenseClient.parseRFC3339("2026-09-26T13:27:43.5Z"))
        ))
        #expect(check.entitlements.isEmpty)
        #expect(check.limits?.maxProcesses == 4)
        #expect(check.processHeartbeat == LicenseCheck.ProcessHeartbeat(tracked: true, intervalSeconds: 300, graceSeconds: 120))
        #expect(check.signedAt == TestServer.now)
    }

    @Test func aFullDeviceRefusesTheSpawnAndKeepsTheBinding() async throws {
        let check = try await server.client(transport: server.transport(body: processLimitReachedBody)).spawnProcess(licenseKey: "CIRRUS-KEY")

        #expect(!check.valid)
        #expect(check.reason == .processLimitReached)
        #expect(check.status == .active)
        #expect(check.process == nil)
        #expect(check.device?.id == "dev00000000000001")
        #expect(check.limits?.maxProcesses == 4)
    }

    @Test func aProcessHeartbeatAfterTheLeaseAnswersProcessNotSpawned() async throws {
        let body = processLimitReachedBody.replacingOccurrences(of: "process_limit_reached", with: "process_not_spawned")
        let check = try await server.client(transport: server.transport(body: body)).processHeartbeat(licenseKey: "CIRRUS-KEY")

        #expect(!check.valid)
        #expect(check.reason == .processNotSpawned)
        #expect(check.process == nil)
    }

    @Test func anExitReturnsTheResult() async throws {
        let exited = try await server.client(transport: server.transport(body: exitedBody)).exitProcess(licenseKey: "CIRRUS-KEY")
        #expect(exited == ProcessExit(exited: true, reason: nil, signedAt: TestServer.now))

        let refused = try await server.client(transport: server.transport(body: #"{"exited":false,"reason":"process_not_spawned"}"#)).exitProcess(licenseKey: "CIRRUS-KEY")
        #expect(refused == ProcessExit(exited: false, reason: .processNotSpawned, signedAt: TestServer.now))
    }
}

let spawnedBody = #"""
{"valid":true,"status":"active","expired":false,"reason":null,"license":{"id":"lic00000000000001","name":"CIRRUS Team Floating Devices #0007","expires_at":"2026-12-20T00:00:00Z","activated_at":"2026-01-22T01:50:56Z"},"entitlements":[],"limits":{"max_devices":50,"max_seats":25,"max_processes":4},"device":{"id":"dev00000000000001","expires_at":"2026-09-26T14:50:43Z"},"heartbeat":{"required":true,"interval_seconds":3600,"grace_seconds":1800},"process":{"id":"prc00000000000001","pid":"4242","expires_at":"2026-09-26T13:27:43.5Z"},"process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":120}}
"""#

let processLimitReachedBody = #"""
{"valid":false,"status":"active","expired":false,"reason":"process_limit_reached","license":{"id":"lic00000000000001","name":"CIRRUS Team Floating Devices #0007","expires_at":"2026-12-20T00:00:00Z","activated_at":"2026-01-22T01:50:56Z"},"entitlements":[],"limits":{"max_devices":50,"max_seats":25,"max_processes":4},"device":{"id":"dev00000000000001","expires_at":"2026-09-26T14:50:43Z"},"heartbeat":{"required":true,"interval_seconds":3600,"grace_seconds":1800},"process":null,"process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":120}}
"""#

let exitedBody = #"{"exited":true,"reason":null}"#
