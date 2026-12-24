import Foundation
import Testing
@testable import Seatify

@Suite struct DistributionClientTests {
    let server = TestServer()

    static func query(of request: URLRequest) throws -> String? {
        let url = try #require(request.url)
        return try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)).percentEncodedQuery
    }

    @Test func aCheckSendsTheVersionAndThePlatformAndTheArchitectureOfTheBuild() async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(version: "1.4.0", licenseKey: "ATLAS-KEY")

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.url?.path == "/v1/products/\(TestServer.productID)/update")
        #expect(try Self.query(of: request) == "version=1.4.0&platform=\(Platform.current.rawValue)&arch=\(Architecture.current.rawValue)")
        #expect(request.value(forHTTPHeaderField: "Seatify-License-Key") == "ATLAS-KEY")
        #expect(request.value(forHTTPHeaderField: "Seatify-Signing-Key") == TestServer.keyID)
        #expect(request.value(forHTTPHeaderField: "Seatify-Nonce") == TestServer.nonce)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "seatify-swift/\(sdkVersion)")
        #expect(request.value(forHTTPHeaderField: "Seatify-Publishable-Key") == nil)
    }

    @Test func aCheckWithoutALicenseKeySendsNoLicenseKeyHeader() async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(version: "1.4.0")

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Seatify-License-Key") == nil)
    }

    @Test func aCheckWithADeviceSendsOnlyTheFingerprintAndOnlyInTheHeader() async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(
            version: "1.4.0",
            licenseKey: "ATLAS-KEY",
            device: TestServer.device
        )

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Seatify-License-Key") == "ATLAS-KEY")
        #expect(request.value(forHTTPHeaderField: "Seatify-Device-Fingerprint") == "test-fingerprint")
        #expect(try Self.query(of: request) == "version=1.4.0&platform=\(Platform.current.rawValue)&arch=\(Architecture.current.rawValue)")
        let headers = try #require(request.allHTTPHeaderFields)
        #expect(!headers.values.contains { $0.contains("test-mac") })
    }

    @Test func aCheckWithoutADeviceSendsNoFingerprint() async throws {
        let transport = server.transport(body: noUpdateBody)
        let client = try server.distributionClient(transport: transport)
        _ = try await client.checkForUpdate(version: "1.4.0", licenseKey: "ATLAS-KEY")
        _ = try await client.checkForUpdate(version: "1.4.0", licenseKey: "ATLAS-KEY", device: nil)

        #expect(transport.requests.count == 2)
        for request in transport.requests {
            #expect(request.value(forHTTPHeaderField: "Seatify-Device-Fingerprint") == nil)
        }
    }

    @Test func aCheckWithoutALicenseKeySendsNoFingerprint() async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(version: "1.4.0", device: TestServer.device)

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Seatify-Device-Fingerprint") == nil)
    }

    @Test(arguments: [
        (" custom fingerprint\r\n", "custom fingerprint"),
        (String(repeating: "x", count: 1024), String(repeating: "x", count: 1024)),
    ])
    func theFingerprintIsSentWithoutTheWhitespaceAroundIt(fingerprint: String, sent: String) async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(
            version: "1.4.0",
            licenseKey: "ATLAS-KEY",
            device: Device(fingerprint: fingerprint)
        )

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Seatify-Device-Fingerprint") == sent)
    }

    @Test(arguments: [
        "", " \n", "a\nb", "a\r\nSeatify-Nonce: b", "a\u{0}b", "a\u{7F}b", "gerät-1", "設備", String(repeating: "x", count: 1025),
    ])
    func aFingerprintThatNoHeaderCanCarryIsLeftOutAndTheCheckSucceeds(fingerprint: String) async throws {
        let transport = server.transport(body: noUpdateBody)
        let check = try await server.distributionClient(transport: transport).checkForUpdate(
            version: "1.4.0",
            licenseKey: "ATLAS-KEY",
            device: Device(fingerprint: fingerprint)
        )

        #expect(check.valid)
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Seatify-License-Key") == "ATLAS-KEY")
        #expect(request.value(forHTTPHeaderField: "Seatify-Nonce") == TestServer.nonce)
        #expect(request.value(forHTTPHeaderField: "Seatify-Device-Fingerprint") == nil)
    }

    @Test func aCheckSendsEveryParameterOfTheCall() async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(
            version: "1.4.0",
            channel: .beta,
            constraint: "1",
            platform: .windows,
            arch: .amd64,
            filetype: "tar.gz"
        )

        let request = try #require(transport.requests.first)
        #expect(try Self.query(of: request) == "version=1.4.0&channel=beta&constraint=1&platform=windows&arch=amd64&filetype=tar.gz")
    }

    @Test func aCheckWithoutPlatformAndArchitectureSendsNeither() async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(version: "1.4.0", platform: nil, arch: nil)

        let request = try #require(transport.requests.first)
        #expect(try Self.query(of: request) == "version=1.4.0")
    }

    @Test func thePlusSignOfBuildMetadataIsEncodedAndTheAnswerVerifies() async throws {
        let transport = server.transport(body: noUpdateBody)
        _ = try await server.distributionClient(transport: transport).checkForUpdate(
            version: "2.1.0-beta.1+42",
            constraint: "2&channel=dev",
            platform: nil,
            arch: nil
        )

        let request = try #require(transport.requests.first)
        #expect(try Self.query(of: request) == "version=2.1.0-beta.1%2B42&constraint=2%26channel%3Ddev")
    }

    @Test func aSignatureOverAnotherQueryIsRefused() async throws {
        let transport = server.transport(body: noUpdateBody) { signing in
            signing.requestTarget = "/v1/products/\(TestServer.productID)/update?version=9.9.9"
        }

        await #expect(throws: SeatifyError.invalidSignature) {
            try await server.distributionClient(transport: transport).checkForUpdate(version: "1.4.0")
        }
    }

    @Test func anUpdateIsDecoded() async throws {
        let client = try server.distributionClient(transport: server.transport(body: updateBody))
        let check = try await client.checkForUpdate(version: "1.1.0")

        #expect(check.valid)
        #expect(check.reason == nil)
        #expect(check.current == "1.1.0")
        #expect(check.signedAt == TestServer.now)

        let update = try #require(check.update)
        #expect(update.id == "rel0000000000001")
        #expect(update.version == "1.4.0")
        #expect(update.channel == .stable)
        #expect(update.name == nil)
        #expect(update.notes == "Updates through Sparkle.")
        #expect(update.publishedAt == Date(timeIntervalSince1970: 1_790_031_600))
        #expect(update.artifacts.count == 2)
        #expect(update.artifacts[1].platform == .unknown("haiku"))
        #expect(update.artifacts[1].arch == .unknown("riscv64"))
        #expect(update.artifacts[1].filetype == nil)
        #expect(update.artifacts[1].vendorSignature == nil)

        let artifact = try #require(update.artifact)
        #expect(artifact == update.artifacts[0])
        #expect(artifact.id == "art0000000000001")
        #expect(artifact.filename == "BEACON-1.4.0.zip")
        #expect(artifact.filetype == "zip")
        #expect(artifact.platform == .darwin)
        #expect(artifact.arch == .universal)
        #expect(artifact.contentType == "application/zip")
        #expect(artifact.size == 53)
        #expect(artifact.sha256 == String(repeating: "ab", count: 32))
        #expect(artifact.signature == "c2lnbmF0dXJl")
        #expect(artifact.signingKeyID == "key0000000000001")
        #expect(artifact.vendorSignature == "dmVuZG9y")
        #expect(artifact.url == URL(string: "https://dist.seatify.test/v1/products/p/releases/1.4.0/artifacts/BEACON-1.4.0.zip"))
    }

    @Test func noUpdateIsAValidAnswerWithoutAnUpdate() async throws {
        let client = try server.distributionClient(transport: server.transport(body: noUpdateBody))
        let check = try await client.checkForUpdate(version: "1.4.0")

        #expect(check.valid)
        #expect(check.reason == nil)
        #expect(check.current == "1.4.0")
        #expect(check.update == nil)
    }

    @Test func aRefusedLicenseIsReturnedWithItsReason() async throws {
        let body = #"{"valid":false,"reason":"suspended","current":"1.1.0","update":null}"#
        let client = try server.distributionClient(transport: server.transport(body: body))
        let check = try await client.checkForUpdate(version: "1.1.0", licenseKey: "ATLAS-KEY")

        #expect(!check.valid)
        #expect(check.reason == .suspended)
        #expect(check.update == nil)
    }

    @Test func anUnknownChannelIsKept() async throws {
        let body = updateBody.replacingOccurrences(of: #""channel":"stable""#, with: #""channel":"nightly""#)
        let client = try server.distributionClient(transport: server.transport(body: body))
        let check = try await client.checkForUpdate(version: "1.1.0")

        #expect(check.update?.channel == .unknown("nightly"))
    }

    @Test(arguments: [
        (400, #"{"message":"The submitted details are not valid.","errors":{"channel":"The channel must be stable, rc, beta, alpha or dev."}}"#, [:],
         SeatifyError.invalidRequest(message: "The submitted details are not valid.", fields: ["channel": "The channel must be stable, rc, beta, alpha or dev."])),
        (401, #"{"message":"A license key is required."}"#, [:],
         SeatifyError.invalidLicenseKey(message: "A license key is required.")),
        (401, #"{"message":"The license key is not valid."}"#, [:],
         SeatifyError.invalidLicenseKey(message: "The license key is not valid.")),
        (404, #"{"message":"The product was not found."}"#, [:],
         SeatifyError.productNotFound),
        (429, #"{"message":"There are too many requests. Try again later."}"#, ["Retry-After": "12"],
         SeatifyError.rateLimited(retryAfter: 12)),
        (500, #"{"message":"Internal Server Error"}"#, [:],
         SeatifyError.unexpectedStatus(status: 500, message: "Internal Server Error")),
    ] as [(Int, String, [String: String], SeatifyError)])
    func anErrorStatusThrowsItsCase(status: Int, body: String, headers: [String: String], expected: SeatifyError) async throws {
        let transport = FakeTransport { request in
            (Data(body.utf8), TestServer.response(to: request, status: status, headers: headers))
        }

        await #expect(throws: expected) {
            try await server.distributionClient(transport: transport).checkForUpdate(version: "1.1.0")
        }
    }

    @Test func aCancelledRequestThrowsTheNetworkCase() async throws {
        let transport = FakeTransport { _ in throw CancellationError() }

        await #expect(throws: SeatifyError.network(URLError(.cancelled))) {
            try await server.distributionClient(transport: transport).checkForUpdate(version: "1.1.0")
        }
    }

    @Test func anotherErrorOfTheTransportThrowsTheNetworkCaseWithTheOriginalError() async throws {
        struct TransportFailure: Error {}
        let transport = FakeTransport { _ in throw TransportFailure() }

        let error = await #expect(throws: SeatifyError.self) {
            try await server.distributionClient(transport: transport).checkForUpdate(version: "1.1.0")
        }
        guard case .network(let urlError) = error else {
            Issue.record("The error is \(String(describing: error)).")
            return
        }
        #expect(urlError.code == .unknown)
        #expect(urlError.userInfo[NSUnderlyingErrorKey] is TransportFailure)
    }

    @Test func aNetworkErrorThrowsTheNetworkCase() async throws {
        let transport = FakeTransport { _ in throw URLError(.timedOut) }

        await #expect(throws: SeatifyError.network(URLError(.timedOut))) {
            try await server.distributionClient(transport: transport).checkForUpdate(version: "1.1.0")
        }
    }

    @Test func theAppcastURLNamesDarwinAndTheArchitectureOfTheBuildAndSendsNoRequest() throws {
        let transport = server.transport(body: noUpdateBody)
        let url = try server.distributionClient(transport: transport).appcastURL()

        #expect(url.absoluteString == "https://dist.seatify.test/v1/products/\(TestServer.productID)/appcast.xml?platform=darwin&arch=\(Architecture.current.rawValue)")
        #expect(transport.requests.isEmpty)
    }

    @Test func theAppcastURLHasEveryParameterOfTheCall() throws {
        let url = try server.distributionClient(transport: server.transport(body: noUpdateBody)).appcastURL(
            version: "1.4.0",
            channel: .beta,
            constraint: "1",
            arch: .amd64,
            filetype: "zip"
        )

        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery == "platform=darwin&version=1.4.0&channel=beta&constraint=1&arch=amd64&filetype=zip")
    }

    @Test func theAppcastURLWithoutAnArchitectureNamesOnlyDarwin() throws {
        let url = try server.distributionClient(transport: server.transport(body: noUpdateBody)).appcastURL(arch: nil)

        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery == "platform=darwin")
    }

    @Test func theAppcastURLEncodesThePlusSignOfBuildMetadata() throws {
        let url = try server.distributionClient(transport: server.transport(body: noUpdateBody)).appcastURL(
            version: "2.1.0-beta.1+42",
            constraint: "2&channel=dev",
            arch: nil
        )

        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery == "platform=darwin&version=2.1.0-beta.1%2B42&constraint=2%26channel%3Ddev")
    }

    @Test func aSigningKeyIDWithoutAKeyIsRefused() {
        #expect(throws: SeatifyError.invalidSigningKey(id: TestServer.keyID)) {
            try DistributionClient(productID: TestServer.productID, signingKeyID: TestServer.keyID, signingKeys: [:])
        }
    }

    @Test func theBuildDefaultsMatchTheTestHost() {
        #if os(macOS)
        #expect(Platform.current == .darwin)
        #else
        #expect(Platform.current == .ios)
        #endif

        #if arch(x86_64)
        #expect(Architecture.current == .amd64)
        #else
        #expect(Architecture.current == .arm64)
        #endif
    }
}

let noUpdateBody = #"{"valid":true,"reason":null,"current":"1.4.0","update":null}"#

let updateBody = """
{"valid":true,"reason":null,"current":"1.1.0","update":{"id":"rel0000000000001","version":"1.4.0","channel":"stable",\
"name":null,"notes":"Updates through Sparkle.","published_at":"2026-09-21T23:00:00Z","artifacts":[\
{"id":"art0000000000001","filename":"BEACON-1.4.0.zip","filetype":"zip","platform":"darwin","arch":"universal",\
"content_type":"application/zip","size":53,"sha256":"\(String(repeating: "ab", count: 32))","signature":"c2lnbmF0dXJl",\
"signing_key_id":"key0000000000001","vendor_signature":"dmVuZG9y",\
"url":"https://dist.seatify.test/v1/products/p/releases/1.4.0/artifacts/BEACON-1.4.0.zip"},\
{"id":"art0000000000002","filename":"BEACON","filetype":null,"platform":"haiku","arch":"riscv64",\
"content_type":"application/octet-stream","size":7,"sha256":"\(String(repeating: "cd", count: 32))","signature":"c2lnbmF0dXJl",\
"signing_key_id":"key0000000000001","vendor_signature":null,\
"url":"https://dist.seatify.test/v1/products/p/releases/1.4.0/artifacts/BEACON"}],\
"artifact":{"id":"art0000000000001","filename":"BEACON-1.4.0.zip","filetype":"zip","platform":"darwin","arch":"universal",\
"content_type":"application/zip","size":53,"sha256":"\(String(repeating: "ab", count: 32))","signature":"c2lnbmF0dXJl",\
"signing_key_id":"key0000000000001","vendor_signature":"dmVuZG9y",\
"url":"https://dist.seatify.test/v1/products/p/releases/1.4.0/artifacts/BEACON-1.4.0.zip"}}}
"""
