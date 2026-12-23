import Foundation
import Testing
@testable import Seatify

// Each test is deprecated, because a call of a deprecated name inside a deprecated function gives
// no compiler warning.
@MainActor
@Suite struct DeprecatedNameTests {
    static let sentUser = ["external_ref": "user-42", "email": "anna@example.com"]

    let fixture = LicenseManagerTests()

    func sentUser(to path: String) throws -> [String: String]? {
        let request = try #require(fixture.transport.requests.first { $0.url?.lastPathComponent == path })
        return try LicenseEndpointTests.json(of: request)["user"] as? [String: String]
    }

    @available(*, deprecated)
    @Test func theCustomerOfAClientClaimIsSentAsTheUser() async throws {
        let client = try fixture.server.client(transport: fixture.transport)

        _ = try await client.claim(licenseKey: "KEY", customer: Customer(externalRef: "user-42", email: "anna@example.com"))

        #expect(try sentUser(to: "claim") == Self.sentUser)
    }

    @available(*, deprecated)
    @Test func theCustomerOfAClientTrialStartIsSentAsTheUser() async throws {
        fixture.transport.answers["start-trial"] = .body(trialStartedBody)
        let client = try fixture.server.client(transport: fixture.transport)

        _ = try await client.startTrial(customer: Customer(externalRef: "user-42", email: "anna@example.com"))

        #expect(try sentUser(to: "start-trial") == Self.sentUser)
    }

    @available(*, deprecated)
    @available(macOS 14, iOS 17, *)
    @Test func theCustomerOfAnActivationIsTheUserOfTheLicense() async throws {
        let manager = try fixture.manager()

        try await manager.activate(licenseKey: LicenseManagerTests.licenseKey, customer: LicenseManagerTests.user)

        #expect(try sentUser(to: "claim") == Self.sentUser)
        #expect(manager.storedCustomer == LicenseManagerTests.user)
        #expect(try fixture.licensed(manager).customer == LicenseManagerTests.user)
    }

    @available(*, deprecated)
    @available(macOS 14, iOS 17, *)
    @Test func theCustomerOfATrialStartIsSentAsTheUser() async throws {
        fixture.transport.answers["start-trial"] = .body(trialStartedBody)
        let manager = try fixture.manager(algorithm: nil)

        try await manager.startTrial(customer: LicenseManagerTests.user)

        #expect(try sentUser(to: "start-trial") == Self.sentUser)
        #expect(manager.storedUser == LicenseManagerTests.user)
    }

    @available(*, deprecated)
    @available(macOS 14, iOS 17, *)
    @Test func theCustomerOfAnImportIsTheUserOfTheLicense() async throws {
        let manager = try fixture.manager()

        try await manager.importLicense(
            licenseKey: LicenseManagerTests.licenseKey,
            customer: LicenseManagerTests.user,
            licenseFile: fixture.checkedOutFile
        )

        #expect(manager.storedUser == LicenseManagerTests.user)
    }

    @available(*, deprecated)
    @available(macOS 14, iOS 17, *)
    @Test func aLicenseCreatedWithACustomerHasTheUser() {
        let license = LicenseManager.License(licenseKey: "DEMO-KEY", customer: LicenseManagerTests.user, id: "demo")

        #expect(license.user == LicenseManagerTests.user)
    }
}
