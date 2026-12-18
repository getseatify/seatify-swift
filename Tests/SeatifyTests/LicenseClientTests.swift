import Foundation
import Testing
@testable import Seatify

@Suite struct LicenseClientTests {
    let server = TestServer()

    @Test func pingSendsTheKeysAndANonce() async throws {
        let transport = server.transport(body: pingBody)
        _ = try await server.client(transport: transport).ping()

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://license.seatify.test/v1/ping")
        #expect(request.value(forHTTPHeaderField: "Seatify-Publishable-Key") == "sfy_pk_test")
        #expect(request.value(forHTTPHeaderField: "Seatify-Signing-Key") == TestServer.keyID)
        #expect(request.value(forHTTPHeaderField: "Seatify-Nonce") == TestServer.nonce)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "seatify-swift/\(sdkVersion)")
    }

    @Test func eachRequestHasANewNonce() async throws {
        let transport = server.transport(body: pingBody)
        let client = try LicenseClient(
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: [TestServer.keyID: server.publicKey],
            baseURL: TestServer.baseURL,
            deviceIdentity: TestServer.device,
            maximumClockSkew: nil,
            transport: transport,
            makeNonce: { UUID().uuidString },
            now: { TestServer.now }
        )

        _ = try await client.ping()
        _ = try await client.ping()

        let nonces = transport.requests.compactMap { $0.value(forHTTPHeaderField: "Seatify-Nonce") }
        #expect(nonces.count == 2)
        #expect(nonces[0] != nonces[1])
    }

    @Test func pingReturnsTheProductAndTheSignedDate() async throws {
        let ping = try await server.client(transport: server.transport(body: pingBody)).ping()

        #expect(ping.product == Ping.Product(id: "y7gpv08uebd0aqsn", name: "Atlas Server", code: "ATLAS"))
        #expect(ping.signedAt == TestServer.now)
    }

    @Test func aBaseURLWithAPortSignsTheHostWithThePort() async throws {
        let transport = server.transport(body: pingBody) { signing in
            #expect(signing.host == "localhost:8443")
        }
        let client = try server.client(baseURL: URL(string: "https://localhost:8443")!, transport: transport)

        _ = try await client.ping()
    }

    @Test func aSignedBodyThatIsNotTheExpectedJSONIsUnreadable() async throws {
        let client = try server.client(transport: server.transport(body: "{}"))

        await #expect(throws: SeatifyError.unreadableAnswer) {
            try await client.ping()
        }
    }

    @Test(arguments: [
        (400, #"{"message":"The submitted details are not valid.","errors":{"device.fingerprint":"A fingerprint is required."}}"#, [:],
         SeatifyError.invalidRequest(message: "The submitted details are not valid.", fields: ["device.fingerprint": "A fingerprint is required."])),
        (400, #"{"message":"The signing key is not known."}"#, [:],
         SeatifyError.invalidRequest(message: "The signing key is not known.", fields: [:])),
        (401, #"{"message":"The publishable key is not valid."}"#, [:],
         SeatifyError.invalidPublishableKey(message: "The publishable key is not valid.")),
        (429, #"{"message":"There are too many requests. Try again later."}"#, ["Retry-After": "30"],
         SeatifyError.rateLimited(retryAfter: 30)),
        (429, #"{"message":"There are too many requests. Try again later."}"#, [:],
         SeatifyError.rateLimited(retryAfter: nil)),
        (500, #"{"message":"Internal Server Error"}"#, [:],
         SeatifyError.unexpectedStatus(status: 500, message: "Internal Server Error")),
        (502, "<html>Bad Gateway</html>", [:],
         SeatifyError.unexpectedStatus(status: 502, message: HTTPURLResponse.localizedString(forStatusCode: 502))),
    ] as [(Int, String, [String: String], SeatifyError)])
    func anErrorStatusThrowsItsCase(status: Int, body: String, headers: [String: String], expected: SeatifyError) async throws {
        let transport = FakeTransport { request in
            (Data(body.utf8), TestServer.response(to: request, status: status, headers: headers))
        }

        await #expect(throws: expected) {
            try await server.client(transport: transport).ping()
        }
    }

    @Test func aCancelledRequestThrowsTheNetworkCase() async throws {
        let transport = FakeTransport { _ in throw CancellationError() }

        await #expect(throws: SeatifyError.network(URLError(.cancelled))) {
            try await server.client(transport: transport).ping()
        }
    }

    @Test func anotherErrorOfTheTransportThrowsTheNetworkCaseWithTheOriginalError() async throws {
        struct TransportFailure: Error {}
        let transport = FakeTransport { _ in throw TransportFailure() }

        let error = await #expect(throws: SeatifyError.self) {
            try await server.client(transport: transport).ping()
        }
        guard case .network(let urlError) = error else {
            Issue.record("The error is \(String(describing: error)).")
            return
        }
        #expect(urlError.code == .unknown)
        #expect(urlError.userInfo[NSUnderlyingErrorKey] is TransportFailure)
    }

    @Test func aNetworkErrorThrowsTheNetworkCase() async throws {
        let transport = FakeTransport { _ in throw URLError(.notConnectedToInternet) }

        await #expect(throws: SeatifyError.network(URLError(.notConnectedToInternet))) {
            try await server.client(transport: transport).ping()
        }
    }

    @Test(arguments: [
        ["other": "teQpoPCaWx9H9XbqwFTozaP4ykLRQWupfQPWiQePQ9g="],
        [TestServer.keyID: "not base64"],
        [TestServer.keyID: "AAAA"],
    ])
    func aSigningKeyThatIsNotValidIsRefused(signingKeys: [String: String]) {
        #expect(throws: SeatifyError.invalidSigningKey(id: TestServer.keyID)) {
            try LicenseClient(publishableKey: "sfy_pk_test", signingKeyID: TestServer.keyID, signingKeys: signingKeys)
        }
    }
}
