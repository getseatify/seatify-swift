import CryptoKit
import Foundation
@testable import Seatify

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sentRequests: [URLRequest] = []
    private let respond: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    init(respond: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
        self.respond = respond
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return sentRequests
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try respondAndRecord(request)
    }

    private func respondAndRecord(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        lock.lock()
        sentRequests.append(request)
        lock.unlock()
        return try respond(request)
    }
}

// The server signs answers the way the API does, so a test can change one part of a signed answer.
struct TestServer: Sendable {
    static let keyID = "testkey000000001"
    static let nonce = "test-nonce"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let baseURL = URL(string: "https://license.seatify.test")!
    static let distributionBaseURL = URL(string: "https://dist.seatify.test")!
    static let productID = "y7gpv08uebd0aqsn"
    static let device = Device(fingerprint: "test-fingerprint", hostname: "test-mac")

    struct Answer {
        var body: Data
        var headers: [String: String]
    }

    struct Signing {
        var key: Curve25519.Signing.PrivateKey
        var keyID: String
        var algorithm = "ed25519"
        var headers = ResponseVerifier.signedHeaders
        var method: String
        var requestTarget: String
        var host: String
        var date: Date
        var body: Data
        var nonce: String
    }

    let key = Curve25519.Signing.PrivateKey()

    var publicKey: String {
        key.publicKey.rawRepresentation.base64EncodedString()
    }

    func client(
        maximumClockSkew: TimeInterval? = 300,
        baseURL: URL = TestServer.baseURL,
        deviceDetails: DeviceDetails = [],
        transport: any HTTPTransport
    ) throws -> LicenseClient {
        try LicenseClient(
            publishableKey: "sfy_pk_test",
            signingKeyID: Self.keyID,
            signingKeys: [Self.keyID: publicKey],
            baseURL: baseURL,
            deviceIdentity: TestServer.device,
            deviceDetails: deviceDetails,
            maximumClockSkew: maximumClockSkew,
            transport: transport,
            makeNonce: { Self.nonce },
            now: { Self.now }
        )
    }

    func distributionClient(
        maximumClockSkew: TimeInterval? = 300,
        signingKeys: [String: String]? = nil,
        transport: any HTTPTransport
    ) throws -> DistributionClient {
        try DistributionClient(
            productID: Self.productID,
            signingKeyID: Self.keyID,
            signingKeys: signingKeys ?? [Self.keyID: publicKey],
            baseURL: Self.distributionBaseURL,
            maximumClockSkew: maximumClockSkew,
            transport: transport,
            makeNonce: { Self.nonce },
            now: { Self.now }
        )
    }

    func transport(
        body: String,
        changeSigning: @escaping @Sendable (inout Signing) -> Void = { _ in },
        changeAnswer: @escaping @Sendable (inout Answer) -> Void = { _ in }
    ) -> FakeTransport {
        FakeTransport { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            var host = components.percentEncodedHost!
            if let port = components.port {
                host += ":\(port)"
            }

            var requestTarget = components.percentEncodedPath
            if let query = components.percentEncodedQuery {
                requestTarget += "?" + query
            }

            var signing = Signing(
                key: key,
                keyID: Self.keyID,
                method: request.httpMethod!,
                requestTarget: requestTarget,
                host: host,
                date: Self.now,
                body: Data(body.utf8),
                nonce: request.value(forHTTPHeaderField: "Seatify-Nonce") ?? ""
            )
            changeSigning(&signing)

            var answer = Self.sign(signing)
            changeAnswer(&answer)

            return (answer.body, Self.response(to: request, status: 200, headers: answer.headers))
        }
    }

    static func sign(_ signing: Signing) -> Answer {
        let digest = "sha-256=" + Data(SHA256.hash(data: signing.body)).base64EncodedString()
        let date = httpDate(signing.date)

        let signingString = [
            "(request-target): " + signing.method.lowercased() + " " + signing.requestTarget,
            "host: " + signing.host,
            "date: " + date,
            "digest: " + digest,
            "seatify-nonce: " + signing.nonce,
        ].joined(separator: "\n")

        let signature = try! signing.key.signature(for: Data(signingString.utf8)).base64EncodedString()

        return Answer(body: signing.body, headers: [
            "Content-Type": "application/json",
            "Date": date,
            "Digest": digest,
            "Seatify-Nonce": signing.nonce,
            "Seatify-Signature": #"keyid="\#(signing.keyID)", algorithm="\#(signing.algorithm)", signature="\#(signature)", headers="\#(signing.headers)""#,
        ])
    }

    static func response(to request: URLRequest, status: Int, headers: [String: String]) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }
}

let pingBody = #"{"message":"pong","api":"license","product":{"id":"y7gpv08uebd0aqsn","name":"Atlas Server","code":"ATLAS"}}"#
