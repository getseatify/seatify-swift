import Foundation
import Testing
@testable import Seatify

@Suite struct LicenseFileCheckTests {
    static let issuedAt = LicenseClient.parseRFC3339(LicenseFileFactory.issuedAt)!
    static let fileExpiresAt = LicenseClient.parseRFC3339(LicenseFileFactory.expiresAt)!
    static let licenseExpiresAt = LicenseClient.parseRFC3339("2027-02-01T00:00:00Z")!
    static let day: TimeInterval = 24 * 60 * 60

    static func contents(
        licenseExpiresAt: String? = "2027-02-01T00:00:00Z",
        strategy: String = "expire",
        gracePeriodSeconds: Int? = nil
    ) throws -> LicenseFileContents {
        let contents = LicenseFileFactory.Contents(
            licenseExpiresAt: licenseExpiresAt,
            strategy: strategy,
            gracePeriodSeconds: gracePeriodSeconds
        )
        return try LicenseClient.decoder.decode(LicenseFileContents.self, from: Data(contents.json.utf8))
    }

    @Test func aLicenseWithNoExpiryIsActive() throws {
        let now = Self.issuedAt.addingTimeInterval(Self.day)

        let check = try Self.contents(licenseExpiresAt: nil).check(now: now)

        #expect(check == LicenseFileCheck(valid: true, status: .active, expired: false, reason: nil, latestSeenAt: now))
    }

    @Test func aLicenseBeforeItsExpiryIsActive() throws {
        let check = try Self.contents().check(now: Self.licenseExpiresAt.addingTimeInterval(-1))

        #expect(check.valid)
        #expect(check.status == .active)
    }

    @Test func aLicenseInTheGracePeriodIsValid() throws {
        let check = try Self.contents(gracePeriodSeconds: 7 * 24 * 60 * 60).check(now: Self.licenseExpiresAt)

        #expect(check.valid)
        #expect(check.status == .grace)
        #expect(!check.expired)
    }

    @Test func aLicenseAfterTheGracePeriodIsExpired() throws {
        let now = Self.licenseExpiresAt.addingTimeInterval(7 * Self.day)

        let check = try Self.contents(gracePeriodSeconds: 7 * 24 * 60 * 60).check(now: now)

        #expect(check == LicenseFileCheck(valid: false, status: .expired, expired: true, reason: .expired, latestSeenAt: now))
    }

    @Test(arguments: [
        ("expire", false),
        ("keep_access", true),
        ("perpetual_fallback", true),
        ("a_new_rule", false),
    ])
    func anExpiredLicenseFollowsTheAfterExpiryRule(strategy: String, valid: Bool) throws {
        let check = try Self.contents(strategy: strategy).check(now: Self.licenseExpiresAt)

        #expect(check.valid == valid)
        #expect(check.status == .expired)
        #expect(check.expired)
        #expect(check.reason == (valid ? nil : .expired))
    }

    @Test func anExpiredFileIsRefused() throws {
        #expect(throws: SeatifyError.licenseFileExpired(expiresAt: Self.fileExpiresAt)) {
            try Self.contents().check(now: Self.fileExpiresAt.addingTimeInterval(1))
        }
    }

    @Test func aFileIsValidUntilTheEndOfItsLifetime() throws {
        let check = try Self.contents(licenseExpiresAt: nil).check(now: Self.fileExpiresAt)

        #expect(check.valid)
    }

    @Test func aClockBeforeTheLatestSeenTimeIsRefused() throws {
        let latestSeenAt = Self.issuedAt.addingTimeInterval(Self.day)

        #expect(throws: SeatifyError.clockMovedBack(latestSeenAt: latestSeenAt)) {
            try Self.contents().check(now: latestSeenAt.addingTimeInterval(-301), latestSeenAt: latestSeenAt)
        }
    }

    @Test func aClockBeforeTheIssueTimeIsRefused() throws {
        #expect(throws: SeatifyError.clockMovedBack(latestSeenAt: Self.issuedAt)) {
            try Self.contents().check(now: Self.issuedAt.addingTimeInterval(-301))
        }
    }

    @Test func aClockThatIsALittleBehindKeepsTheLatestSeenTime() throws {
        let latestSeenAt = Self.issuedAt.addingTimeInterval(Self.day)

        let check = try Self.contents().check(now: latestSeenAt.addingTimeInterval(-300), latestSeenAt: latestSeenAt)

        #expect(check.valid)
        #expect(check.latestSeenAt == latestSeenAt)
    }

    @Test func aClockThatIsALittleBehindTheIssueTimeIsAccepted() throws {
        let check = try Self.contents().check(now: Self.issuedAt.addingTimeInterval(-10))

        #expect(check.latestSeenAt == Self.issuedAt)
    }

    @Test func aMaximumClockSkewOfZeroRefusesAnyEarlierClock() throws {
        #expect(throws: SeatifyError.clockMovedBack(latestSeenAt: Self.issuedAt)) {
            try Self.contents().check(now: Self.issuedAt.addingTimeInterval(-1), maximumClockSkew: 0)
        }
    }

    @Test func theLatestSeenTimeDecidesTheStatusWhenTheClockIsALittleBehind() throws {
        let latestSeenAt = Self.licenseExpiresAt.addingTimeInterval(60)

        let check = try Self.contents().check(now: Self.licenseExpiresAt.addingTimeInterval(-60), latestSeenAt: latestSeenAt)

        #expect(check.status == .expired)
    }

    @Test func aLatestSeenTimeAfterTheLifetimeRefusesTheFile() throws {
        #expect(throws: SeatifyError.licenseFileExpired(expiresAt: Self.fileExpiresAt)) {
            try Self.contents().check(now: Self.fileExpiresAt.addingTimeInterval(-60), latestSeenAt: Self.fileExpiresAt.addingTimeInterval(60))
        }
    }
}
