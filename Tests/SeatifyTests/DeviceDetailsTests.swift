import Foundation
import Testing
@testable import Seatify

@Suite struct DeviceDetailsTests {
    static let all: DeviceDetails = [.platform, .application, .model, .locale]
    static let bundleInfo: [String: String] = ["CFBundleShortVersionString": "2.4.1", "CFBundleVersion": "812"]

    let server = TestServer()

    enum StoringEndpoint: CaseIterable, Sendable {
        case claim, validate, heartbeat, checkOut, startTrial

        func call(_ client: LicenseClient) async throws {
            switch self {
            case .claim: _ = try await client.claim(licenseKey: "ATLAS-KEY")
            case .validate: _ = try await client.validate(licenseKey: "ATLAS-KEY")
            case .heartbeat: _ = try await client.heartbeat(licenseKey: "ATLAS-KEY")
            case .checkOut: _ = try await client.checkOut(licenseKey: "ATLAS-KEY")
            case .startTrial: _ = try await client.startTrial()
            }
        }

        var answer: String {
            switch self {
            case .checkOut: checkedOutBody
            case .startTrial: trialStartedBody
            default: validBody
            }
        }
    }

    @Test(arguments: StoringEndpoint.allCases)
    func anEndpointSendsTheChosenDetails(endpoint: StoringEndpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        try await endpoint.call(server.client(deviceDetails: Self.all, transport: transport))

        let details = SystemDetails(Self.all)
        let json = try LicenseEndpointTests.json(of: try #require(transport.requests.first))
        #expect(json["device"] as? [String: String] == [
            "fingerprint": "test-fingerprint",
            "hostname": "test-mac",
            "platform": try #require(details.platform),
            "platform_version": try #require(details.platformVersion),
            "arch": try #require(details.arch),
            "model": try #require(details.model),
        ])
        let app = try #require(json["app"] as? [String: String])
        #expect(app["locale"] == Locale.preferredLanguages.first)
    }

    @Test(arguments: StoringEndpoint.allCases)
    func anEmptySetSendsNoDetails(endpoint: StoringEndpoint) async throws {
        let transport = server.transport(body: endpoint.answer)
        try await endpoint.call(server.client(deviceDetails: [], transport: transport))

        let json = try LicenseEndpointTests.json(of: try #require(transport.requests.first))
        #expect(json["device"] as? [String: String] == ["fingerprint": "test-fingerprint", "hostname": "test-mac"])
        #expect(json["app"] == nil)
    }

    @Test(arguments: ["release", "spawn", "heartbeat", "exit"])
    func aCallThatStoresNoDetailsSendsNone(call: String) async throws {
        let transport = server.transport(body: ["release": releasedBody, "exit": exitedBody][call] ?? spawnedBody)
        let client = try server.client(deviceDetails: Self.all, transport: transport)
        switch call {
        case "release": _ = try await client.release(licenseKey: "ATLAS-KEY")
        case "spawn": _ = try await client.spawnProcess(licenseKey: "ATLAS-KEY")
        case "heartbeat": _ = try await client.processHeartbeat(licenseKey: "ATLAS-KEY")
        default: _ = try await client.exitProcess(licenseKey: "ATLAS-KEY")
        }

        let json = try LicenseEndpointTests.json(of: try #require(transport.requests.first))
        #expect(json["device"] as? [String: String] == ["fingerprint": "test-fingerprint", "hostname": "test-mac"])
        #expect(json["app"] == nil)
    }

    @Test func theApplicationIsSentWithItsVersionAndItsBuild() throws {
        let body = LicenseRequestBody(key: "ATLAS-KEY", device: TestServer.device, details: SystemDetails(.application, bundleInfo: Self.bundleInfo))

        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        #expect(json["app"] as? [String: String] == ["version": "2.4.1", "build": "812"])
    }

    @Test func anApplicationWithoutAVersionSendsNoAppObject() throws {
        let body = LicenseRequestBody(key: "ATLAS-KEY", device: TestServer.device, details: SystemDetails(.application, bundleInfo: nil))

        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        #expect(json["app"] == nil)
    }

    @Test func eachDetailSetsOnlyItsOwnValues() {
        let platform = SystemDetails(.platform, bundleInfo: Self.bundleInfo)
        #expect(platform.platform != nil && platform.platformVersion != nil && platform.arch != nil)
        #expect(platform.model == nil && platform.appVersion == nil && platform.appBuild == nil && platform.locale == nil)

        let application = SystemDetails(.application, bundleInfo: Self.bundleInfo)
        #expect(application.appVersion == "2.4.1" && application.appBuild == "812")
        #expect(application.platform == nil && application.platformVersion == nil && application.arch == nil)
        #expect(application.model == nil && application.locale == nil)
    }

    @Test func theClientSendsThePlatformAndTheApplicationByDefault() throws {
        let signingKeys = [TestServer.keyID: server.publicKey]

        let client = try LicenseClient(publishableKey: "sfy_pk_test", signingKeyID: TestServer.keyID, signingKeys: signingKeys)
        let other = try LicenseClient(publishableKey: "sfy_pk_test", signingKeyID: TestServer.keyID, signingKeys: signingKeys, deviceDetails: .model)

        #expect(client.deviceDetails == [.platform, .application])
        #expect(other.deviceDetails == .model)
    }

    @available(macOS 14, iOS 17, *)
    @MainActor
    @Test func theManagerPassesTheDetailsToItsClient() throws {
        let signingKeys = [TestServer.keyID: server.publicKey]

        let manager = try LicenseManager(
            productID: TestServer.productID,
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: signingKeys,
            licenseFileAlgorithm: nil
        )
        let other = try LicenseManager(
            productID: TestServer.productID,
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: signingKeys,
            licenseFileAlgorithm: nil,
            deviceDetails: []
        )

        #expect(manager.client.deviceDetails == [.platform, .application])
        #expect(other.client.deviceDetails == [])
    }

    @Test(arguments: [(15, 2, 0, "15.2"), (15, 2, 1, "15.2.1"), (26, 0, 0, "26.0")])
    func aVersionWithoutAPatchHasTwoNumbers(major: Int, minor: Int, patch: Int, expected: String) {
        let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)

        #expect(SystemDetails.versionString(version) == expected)
    }

    #if targetEnvironment(macCatalyst)
    @Test func aCatalystApplicationReportsTheVersionOfMacOS() {
        let details = SystemDetails(Self.all)

        #expect(details.platform == "darwin")
        #expect(details.platformVersion == SystemDetails.systemString("kern.osproductversion"))
    }
    #endif

    #if os(macOS)
    @Test func theMacReportsItsOwnValues() throws {
        let details = SystemDetails(Self.all)

        #expect(details.platform == "darwin")
        #expect(details.platformVersion == (try Self.run("/usr/bin/sw_vers", "-productVersion")))
        #expect(details.model == (try Self.run("/usr/sbin/sysctl", "-n", "hw.model")))
    }

    // The same assertion holds for an Intel build under Rosetta, whose Architecture.current is amd64.
    @Test func theArchitectureIsTheProcessorOfTheMac() throws {
        let isARM = try Self.run("/usr/sbin/sysctl", "-in", "hw.optional.arm64") == "1"

        #expect(SystemDetails(.platform).arch == (isARM ? "arm64" : "amd64"))
    }

    private static func run(_ path: String, _ arguments: String...) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif
}
