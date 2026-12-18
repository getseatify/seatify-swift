import CryptoKit
import Foundation
import Testing
@testable import Seatify

@Suite struct SignatureTests {
    let server = TestServer()

    struct Change: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var signing: @Sendable (inout TestServer.Signing) -> Void = { _ in }
        var answer: @Sendable (inout TestServer.Answer) -> Void = { _ in }
    }

    static let changes: [Change] = [
        Change(testDescription: "a changed body", answer: { $0.body = Data(#"{"product":{"id":"x","name":"x","code":"x"}}"#.utf8) }),
        Change(testDescription: "a changed body with a new digest", signing: { $0.body = Data("{}".utf8) }, answer: { $0.body = Data(pingBody.utf8) }),
        Change(testDescription: "a digest that is missing", answer: { $0.headers["Digest"] = nil }),
        Change(testDescription: "a signature that is missing", answer: { $0.headers["Seatify-Signature"] = nil }),
        Change(testDescription: "a date that is missing", answer: { $0.headers["Date"] = nil }),
        Change(testDescription: "a date that is not an HTTP date", answer: { $0.headers["Date"] = "2027-01-15T08:00:00Z" }),
        Change(testDescription: "a changed date", answer: { $0.headers["Date"] = TestServer.httpDate(TestServer.now.addingTimeInterval(1)) }),
        Change(testDescription: "another nonce", signing: { $0.nonce = "other-nonce" }),
        Change(testDescription: "no nonce", signing: { $0.nonce = "" }),
        Change(testDescription: "another path", signing: { $0.requestTarget = "/v1/licenses/validate" }),
        Change(testDescription: "another method", signing: { $0.method = "POST" }),
        Change(testDescription: "another host", signing: { $0.host = "license.seatify.dev" }),
        Change(testDescription: "an unknown key ID", signing: { $0.keyID = "otherkey00000001" }),
        Change(testDescription: "another key under the same key ID", signing: { $0.key = Curve25519.Signing.PrivateKey() }),
        Change(testDescription: "another algorithm", signing: { $0.algorithm = "rsa-sha256" }),
        Change(testDescription: "other signed headers", signing: { $0.headers = "(request-target) host date digest" }),
        Change(testDescription: "a parameter without quotes", answer: {
            $0.headers["Seatify-Signature"] = $0.headers["Seatify-Signature"]!.replacingOccurrences(of: #"algorithm="ed25519""#, with: "algorithm=ed25519")
        }),
        Change(testDescription: "a signature that is not Base64", answer: {
            let header = $0.headers["Seatify-Signature"]!
            let start = header.range(of: #"signature=""#)!.upperBound
            let end = header[start...].firstIndex(of: "\"")!
            $0.headers["Seatify-Signature"] = header.replacingCharacters(in: start..<end, with: "not base64")
        }),
    ]

    @Test(arguments: changes)
    func anAnswerThatWasChangedIsRefused(change: Change) async throws {
        let transport = server.transport(body: pingBody, changeSigning: change.signing, changeAnswer: change.answer)

        await #expect(throws: SeatifyError.invalidSignature) {
            try await server.client(transport: transport).ping()
        }
    }

    @Test func anOldKeyInTheMapStillVerifies() async throws {
        let oldKey = Curve25519.Signing.PrivateKey()
        let transport = server.transport(body: pingBody) { signing in
            signing.key = oldKey
            signing.keyID = "oldkey0000000001"
        }
        let client = try LicenseClient(
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: [
                TestServer.keyID: server.publicKey,
                "oldkey0000000001": oldKey.publicKey.rawRepresentation.base64EncodedString(),
            ],
            baseURL: TestServer.baseURL,
            deviceIdentity: TestServer.device,
            maximumClockSkew: 300,
            transport: transport,
            makeNonce: { TestServer.nonce },
            now: { TestServer.now }
        )

        _ = try await client.ping()
    }

    @Test(arguments: [-301.0, 301.0])
    func aDateOutsideTheLimitIsAClockMismatch(offset: TimeInterval) async throws {
        let signedAt = TestServer.now.addingTimeInterval(offset)
        let transport = server.transport(body: pingBody) { $0.date = signedAt }

        await #expect(throws: SeatifyError.clockMismatch(signedAt: signedAt)) {
            try await server.client(transport: transport).ping()
        }
    }

    @Test(arguments: [-300.0, 300.0])
    func aDateInsideTheLimitIsAccepted(offset: TimeInterval) async throws {
        let transport = server.transport(body: pingBody) { $0.date = TestServer.now.addingTimeInterval(offset) }

        _ = try await server.client(transport: transport).ping()
    }

    @Test func noLimitAcceptsAnyDate() async throws {
        let signedAt = TestServer.now.addingTimeInterval(-86_400 * 365)
        let transport = server.transport(body: pingBody) { $0.date = signedAt }

        let ping = try await server.client(maximumClockSkew: nil, transport: transport).ping()

        #expect(ping.signedAt == signedAt)
    }

    @Test func theClientsDoNotCheckTheDateByDefault() throws {
        let licenseClient = try LicenseClient(
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: [TestServer.keyID: server.publicKey]
        )
        let distributionClient = try DistributionClient(
            productID: "y7gpv08uebd0aqsn",
            signingKeyID: TestServer.keyID,
            signingKeys: [TestServer.keyID: server.publicKey]
        )

        #expect(licenseClient.verifier.maximumClockSkew == nil)
        #expect(distributionClient.verifier.maximumClockSkew == nil)
    }

    @Test(arguments: [",", " , ", ",  ", ",\t"])
    func aSignatureHeaderWithOtherSpacingVerifies(separator: String) async throws {
        let transport = server.transport(body: pingBody, changeAnswer: {
            $0.headers["Seatify-Signature"] = " " + $0.headers["Seatify-Signature"]!.replacingOccurrences(of: "\", ", with: "\"" + separator) + " "
        })

        _ = try await server.client(transport: transport).ping()
    }

    @Test func aChangedAnswerWithAnOldDateIsNotAClockMismatch() async throws {
        let transport = server.transport(
            body: pingBody,
            changeSigning: { $0.date = TestServer.now.addingTimeInterval(-3600) },
            changeAnswer: { $0.body = Data("{}".utf8) }
        )

        await #expect(throws: SeatifyError.invalidSignature) {
            try await server.client(transport: transport).ping()
        }
    }
}
