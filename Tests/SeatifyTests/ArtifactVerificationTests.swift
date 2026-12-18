import CryptoKit
import Foundation
import Testing
@testable import Seatify

@Suite struct ArtifactVerificationTests {
    let server = TestServer()

    static func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("seatify-\(UUID().uuidString)")
        try data.write(to: url)
        return url
    }

    static func artifact(
        of data: Data,
        signedBy key: Curve25519.Signing.PrivateKey,
        keyID: String = TestServer.keyID,
        signedHex: String? = nil
    ) throws -> Artifact {
        let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let signature = try key.signature(for: Data("artifact/\(signedHex ?? sha256)".utf8))
        return Artifact(
            id: "art0000000000001",
            filename: "Atlas.dmg",
            filetype: "dmg",
            platform: .darwin,
            arch: .universal,
            contentType: "application/x-apple-diskimage",
            size: Int64(data.count),
            sha256: sha256,
            signature: signature.base64EncodedString(),
            signingKeyID: keyID,
            vendorSignature: nil,
            url: URL(string: "https://dist.seatify.test/v1/products/p/releases/1.0.0/artifacts/Atlas.dmg")!
        )
    }

    static let contents = Data((0..<(3 * 1_048_576 + 17)).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    @Test(arguments: [Data(), Data("small".utf8), contents])
    func aFileSignedByAnEmbeddedKeyIsValid(data: Data) async throws {
        let file = try Self.write(data)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = try server.distributionClient(transport: FakeTransport { _ in throw URLError(.unknown) })

        try await client.verify(try Self.artifact(of: data, signedBy: server.key), fileAt: file)
    }

    @Test func aFileSignedByAnOlderEmbeddedKeyIsValid() async throws {
        let olderKey = Curve25519.Signing.PrivateKey()
        let file = try Self.write(Self.contents)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = try server.distributionClient(
            signingKeys: [
                TestServer.keyID: server.publicKey,
                "olderkey00000001": olderKey.publicKey.rawRepresentation.base64EncodedString(),
            ],
            transport: FakeTransport { _ in throw URLError(.unknown) }
        )

        try await client.verify(try Self.artifact(of: Self.contents, signedBy: olderKey, keyID: "olderkey00000001"), fileAt: file)
    }

    @Test func aChangedFileIsRefused() async throws {
        var changed = Self.contents
        changed[2_000_000] ^= 1
        let file = try Self.write(changed)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = try server.distributionClient(transport: FakeTransport { _ in throw URLError(.unknown) })

        await #expect(throws: SeatifyError.invalidArtifact) {
            try await client.verify(try Self.artifact(of: Self.contents, signedBy: server.key), fileAt: file)
        }
    }

    @Test func aSignatureOfAnotherKeyIsRefused() async throws {
        let file = try Self.write(Self.contents)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = try server.distributionClient(transport: FakeTransport { _ in throw URLError(.unknown) })

        await #expect(throws: SeatifyError.invalidArtifact) {
            try await client.verify(try Self.artifact(of: Self.contents, signedBy: Curve25519.Signing.PrivateKey()), fileAt: file)
        }
    }

    @Test func aKeyIDWithoutAnEmbeddedKeyIsRefused() async throws {
        let file = try Self.write(Self.contents)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = try server.distributionClient(transport: FakeTransport { _ in throw URLError(.unknown) })

        await #expect(throws: SeatifyError.invalidArtifact) {
            try await client.verify(try Self.artifact(of: Self.contents, signedBy: server.key, keyID: "unknownkey000001"), fileAt: file)
        }
    }

    @Test func aSignatureOverTheUpperCaseHexIsRefused() async throws {
        let file = try Self.write(Self.contents)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = try server.distributionClient(transport: FakeTransport { _ in throw URLError(.unknown) })
        let upperCaseHex = SHA256.hash(data: Self.contents).map { String(format: "%02X", $0) }.joined()

        await #expect(throws: SeatifyError.invalidArtifact) {
            try await client.verify(try Self.artifact(of: Self.contents, signedBy: server.key, signedHex: upperCaseHex), fileAt: file)
        }
    }

    @Test func aMissingFileThrowsTheErrorOfReadingIt() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("seatify-missing-\(UUID().uuidString)")
        let client = try server.distributionClient(transport: FakeTransport { _ in throw URLError(.unknown) })

        await #expect(throws: CocoaError.self) {
            try await client.verify(try Self.artifact(of: Self.contents, signedBy: server.key), fileAt: missing)
        }
    }
}
