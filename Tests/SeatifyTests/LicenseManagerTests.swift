import Foundation
import Security
import Testing
@testable import Seatify

@MainActor
@Suite struct LicenseManagerTests {
    static let licenseKey = LicenseFileFactory.licenseKey
    static let user = LicenseUser(externalRef: "user-42", email: "anna@example.com")
    static let fileExpiry = Date(timeIntervalSince1970: 1_802_592_000)

    let server = TestServer()
    let files = LicenseFileFactory()
    let keychain = InMemoryKeychain()
    let clock = TestClock(TestServer.now)
    let transport = RoutingTransport()
    let checkedOutFile: String

    init() {
        checkedOutFile = files.certificate(algorithm: .plain)
        transport.server = server
        transport.answers = [
            "claim": .body(untrackedValidBody),
            "validate": .body(untrackedValidBody),
            "check-out": .body(checkOutBody(checkedOutFile)),
            "release": .body(releasedBody),
        ]
    }

    @available(macOS 14, iOS 17, *)
    func manager(algorithm: LicenseFileAlgorithm? = .plain) throws -> LicenseManager {
        var signingKeys = files.signingKeys
        signingKeys[TestServer.keyID] = server.publicKey
        return LicenseManager(
            client: try server.client(maximumClockSkew: nil, transport: transport),
            signingKeys: signingKeys,
            licenseFileAlgorithm: algorithm,
            store: store,
            clock: clock
        )
    }

    var store: LicenseStore {
        LicenseStore(productID: TestServer.productID, accessGroup: nil, items: keychain)
    }

    func storeLicense(file: String? = nil, latestSeenAt: Date = TestServer.now) throws {
        try store.save(StoredLicense(licenseKey: Self.licenseKey, user: Self.user, latestSeenAt: latestSeenAt, licenseFile: file))
    }

    func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<2_000 {
            if condition() {
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        Issue.record("The condition did not become true.", sourceLocation: sourceLocation)
    }

    @available(macOS 14, iOS 17, *)
    func licensed(_ manager: LicenseManager) throws -> LicenseManager.License {
        guard case .licensed(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            throw SeatifyError.unreadableAnswer
        }
        return license
    }

    // MARK: start

    @available(macOS 14, iOS 17, *)
    @Test func theStateIsLoadingBeforeStart() throws {
        #expect(try manager().state == .loading)
    }

    @available(macOS 14, iOS 17, *)
    @Test func startWithoutAStoredLicenseIsUnlicensed() async throws {
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unlicensed)
        #expect(transport.paths.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func startUsesAValidStoredFileWithoutTheNetwork() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.goOffline()
        clock.now = TestServer.now.addingTimeInterval(86_400)
        let manager = try manager()

        await manager.start()

        let license = try licensed(manager)
        #expect(transport.paths.isEmpty)
        #expect(license.licenseKey == Self.licenseKey)
        #expect(license.user == Self.user)
        #expect(license.name == "ATLAS Perpetual Desktop #0016")
        #expect(license.entitlements.map(\.code) == ["API_ACCESS", "AUDIT_LOG"])
        #expect(license.verifiedAt == TestServer.now)
        #expect(license.licenseFileExpiresAt == Self.fileExpiry)
        #expect(try store.load()?.latestSeenAt == clock.now)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aStartFromAValidFileValidatesRightAfterItReturns() async throws {
        let file = files.certificate(algorithm: .plain)
        try storeLicense(file: file)
        transport.answers["validate"] = .body(suspendedBody)
        let manager = try manager()

        await manager.start()

        _ = try licensed(manager)
        #expect(transport.paths.isEmpty)
        await waitUntil { manager.state.refusalReason == .suspended }
        #expect(transport.paths == ["validate"])
        #expect(try store.load()?.licenseFile == nil)
    }

    // MARK: stored refusals

    @available(macOS 14, iOS 17, *)
    @Test func aRefusalCarriesTheLicenseOfTheAnswer() async throws {
        try storeLicense()
        transport.answers["validate"] = .body(suspendedBody)
        let manager = try manager()

        await manager.start()

        guard case .refused(.suspended, let license?) = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(license.id == "lic00000000000001")
        #expect(license.status == .suspended)
        #expect(license.licenseKey == Self.licenseKey)
        #expect(license.user == Self.user)
        #expect(license.verifiedAt == TestServer.now)
        #expect(license.licenseFileExpiresAt == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefusalWithoutLicenseDataHasNoLicense() async throws {
        try storeLicense()
        transport.answers["validate"] = .body(licenseNotFoundBody)
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .refused(.licenseNotFound, nil))
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [suspendedBody, licenseNotFoundBody, trialEndedBody])
    func aStartWithoutANetworkShowsTheStoredRefusal(body: String) async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.answers["validate"] = .body(body)
        let manager = try manager()
        await manager.start()
        await waitUntil { manager.state.refusalReason != nil || { if case .trialEnded = manager.state { true } else { false } }() }
        #expect(try store.load()?.licenseFile == nil)

        transport.goOffline()
        let offline = try self.manager()
        await offline.start()

        #expect(offline.state == manager.state)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidAnswerRemovesTheStoredRefusal() async throws {
        try storeLicense()
        transport.answers["validate"] = .body(suspendedBody)
        let manager = try manager()
        await manager.start()
        #expect(try store.load()?.refusal != nil)

        transport.answers["validate"] = .body(untrackedValidBody)
        try await manager.refresh()

        _ = try licensed(manager)
        #expect(try store.load()?.refusal == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefusalForTheProcessLimitIsNotStored() async throws {
        try storeLicense()
        transport.answers["validate"] = .body(untrackedValidBody.replacingOccurrences(
            of: #""process_heartbeat":{"tracked":false,"interval_seconds":null,"grace_seconds":null}"#,
            with: #""process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":null}"#
        ))
        transport.answers["processes/spawn"] = .body(trackedRefusalBody("process_limit_reached"))
        let manager = try manager()

        await manager.start()

        #expect(manager.state.refusalReason == .processLimitReached)
        #expect(try store.load()?.refusal == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func startWithoutAFileValidatesOnline() async throws {
        try storeLicense()
        let manager = try manager(algorithm: nil)

        await manager.start()

        let license = try licensed(manager)
        #expect(transport.paths == ["validate"])
        #expect(license.name == "CIRRUS Team Floating Devices #0007")
        #expect(license.verifiedAt == TestServer.now)
        #expect(license.licenseFileExpiresAt == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func startOfflineWithoutAFileIsUnverified() async throws {
        try storeLicense()
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func startOfflineWithAnExpiredFileIsUnverifiedWithTheFileError() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.goOffline()
        clock.now = Self.fileExpiry.addingTimeInterval(1)
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unverified(.licenseFileExpired(expiresAt: Self.fileExpiry)))
    }

    @available(macOS 14, iOS 17, *)
    @Test func startOfflineAfterTheClockMovedBackIsUnverified() async throws {
        let latestSeenAt = TestServer.now.addingTimeInterval(7 * 86_400)
        try storeLicense(file: files.certificate(algorithm: .plain), latestSeenAt: latestSeenAt)
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unverified(.clockMovedBack(latestSeenAt: latestSeenAt)))
    }

    @available(macOS 14, iOS 17, *)
    @Test func startWithAnExpiredFileValidatesOnlineAndStoresANewFile() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        clock.now = Self.fileExpiry.addingTimeInterval(1)
        var contents = LicenseFileFactory.Contents()
        contents.issued = "2027-02-14T08:00:00Z"
        contents.expiry = "2027-03-16T08:00:00Z"
        let newFile = files.certificate(contents, algorithm: .plain)
        transport.answers["check-out"] = .body(checkOutBody(newFile))
        let manager = try manager()

        await manager.start()

        let license = try licensed(manager)
        #expect(transport.paths == ["validate", "check-out"])
        #expect(license.licenseFileExpiresAt == LicenseClient.parseRFC3339("2027-03-16T08:00:00Z"))
        #expect(try store.load()?.licenseFile == newFile)
    }

    @available(macOS 14, iOS 17, *)
    @Test func startOfflineWithAFileThatShowsAnExpiredLicenseIsRefused() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.licenseExpiresAt = "2027-01-01T00:00:00Z"
        try storeLicense(file: files.certificate(contents, algorithm: .plain))
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(manager.state.refusalReason == .expired)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aDamagedStoredFileIsRemoved() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain) { $0.sig = "AAAA" })
        transport.answers["check-out"] = .body(checkOutRefusedBody)
        let manager = try manager()

        await manager.start()

        #expect(try licensed(manager).licenseFileExpiresAt == nil)
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aDamagedStoredFileIsRemovedWithoutTheNetwork() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain) { $0.sig = "AAAA" })
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        #expect(try store.load() == StoredLicense(licenseKey: Self.licenseKey, user: Self.user, latestSeenAt: TestServer.now))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aDamagedStoredFileIsRemovedBeforeTheValidationIsAnswered() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain) { $0.sig = "AAAA" })
        transport.delays["validate"] = 0.2
        let manager = try manager()

        let start = Task { await manager.start() }
        await waitUntil { transport.paths == ["validate"] }

        #expect(try store.load()?.licenseFile == nil)
        await start.value
    }

    @available(macOS 14, iOS 17, *)
    @Test func aKeychainThatCannotBeReadIsItsOwnState() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        keychain.failingStatus[.copy] = errSecInteractionNotAllowed
        let manager = try manager()

        await manager.start()
        #expect(manager.state == .storageUnavailable(status: errSecInteractionNotAllowed))

        keychain.failingStatus = [:]
        await manager.start()
        _ = try licensed(manager)
    }

    // MARK: activate

    @available(macOS 14, iOS 17, *)
    @Test func anActivationStoresTheKeyTheUserAndTheFile() async throws {
        let manager = try manager()

        try await manager.activate(licenseKey: "  atlas-7ab34-bamj7-sb9h4-qxjtt\n", user: Self.user)

        let license = try licensed(manager)
        #expect(transport.paths == ["claim", "check-out"])
        #expect(try transport.sentKeys() == [Self.licenseKey, Self.licenseKey])
        #expect(license.licenseKey == Self.licenseKey)
        #expect(license.user == Self.user)
        #expect(license.verifiedAt == TestServer.now)
        #expect(license.licenseFileExpiresAt == Self.fileExpiry)
        #expect(try store.load() == StoredLicense(
            licenseKey: Self.licenseKey,
            user: Self.user,
            latestSeenAt: TestServer.now,
            licenseFile: checkedOutFile
        ))
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationOpensAnEncryptedFileForThisDevice() async throws {
        let file = files.certificate(LicenseFileFactory.deviceContents, algorithm: .encrypted, keyFingerprint: LicenseFileFactory.fingerprint)
        transport.answers["check-out"] = .body(checkOutBody(file))
        let manager = try manager(algorithm: .encrypted)

        try await manager.activate(licenseKey: Self.licenseKey)

        #expect(try licensed(manager).licenseFileExpiresAt == Self.fileExpiry)
        #expect(try store.load()?.licenseFile == file)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefusedActivationThrowsAndKeepsTheState() async throws {
        transport.answers["claim"] = .body(suspendedBody)
        let manager = try manager()
        await manager.start()

        await #expect(throws: SeatifyError.licenseRefused(reason: .suspended)) {
            try await manager.activate(licenseKey: Self.licenseKey)
        }

        #expect(manager.state == .unlicensed)
        #expect(try store.load() == nil)
        #expect(transport.paths == ["claim"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationWithoutOfflineValidationStoresNoFile() async throws {
        transport.answers["check-out"] = .body(checkOutRefusedBody)
        let manager = try manager()

        try await manager.activate(licenseKey: Self.licenseKey)

        #expect(try licensed(manager).licenseFileExpiresAt == nil)
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aManagerWithoutAnAlgorithmChecksOutNoFile() async throws {
        let manager = try manager(algorithm: nil)

        try await manager.activate(licenseKey: Self.licenseKey)

        _ = try licensed(manager)
        #expect(transport.paths == ["claim"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationWhoseCheckOutFailsStoresTheLicenseWithoutAFile() async throws {
        transport.answers["check-out"] = .offline
        let manager = try manager()

        try await manager.activate(licenseKey: Self.licenseKey)

        #expect(try licensed(manager).licenseFileExpiresAt == nil)
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationWithTheWrongAlgorithmThrowsAndStoresNothing() async throws {
        let manager = try manager(algorithm: .encrypted)

        await #expect(throws: SeatifyError.invalidLicenseFile) {
            try await manager.activate(licenseKey: Self.licenseKey)
        }

        #expect(manager.state == .loading)
        #expect(try store.load() == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefusedCheckOutAfterTheClaimThrows() async throws {
        transport.answers["check-out"] = .body(#"{"valid":false,"reason":"suspended","certificate":null,"issued":null,"expires_at":null,"ttl":null}"#)
        let manager = try manager()

        await #expect(throws: SeatifyError.licenseRefused(reason: .suspended)) {
            try await manager.activate(licenseKey: Self.licenseKey)
        }

        #expect(try store.load() == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationThatCannotBeStoredThrowsAndKeepsTheState() async throws {
        keychain.failingStatus[.update] = errSecInteractionNotAllowed
        let manager = try manager()

        await #expect(throws: SeatifyError.storageUnavailable(status: errSecInteractionNotAllowed)) {
            try await manager.activate(licenseKey: Self.licenseKey)
        }

        #expect(manager.state == .loading)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationWithAClockThatIsBehindHasARunningLease() async throws {
        transport.answers["claim"] = .body(LicenseManagerScheduleTests.validWithoutProcessesBody)
        clock.now = TestServer.now.addingTimeInterval(-3 * 3_600)
        let manager = try manager(algorithm: nil)

        try await manager.activate(licenseKey: Self.licenseKey)

        _ = try licensed(manager)
        #expect(transport.paths == ["claim"])
    }

    // MARK: refresh

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [
        (suspendedBody, LicenseReason.suspended),
        (licenseNotFoundBody, .licenseNotFound),
        (refusedBody("not_claimed"), .notClaimed),
    ])
    func aRevokingRefusalRemovesTheFileAndKeepsTheKey(body: String, reason: LicenseReason) async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let manager = try manager()
        await manager.start()
        transport.answers["validate"] = .body(body)

        try await manager.refresh()

        #expect(manager.state.refusalReason == reason)
        #expect(try store.load()?.licenseKey == Self.licenseKey)
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [
        ("device_required", LicenseReason.deviceRequired),
        ("new_reason", .unknown("new_reason")),
    ])
    func everyOtherRefusalRemovesTheFileToo(rawReason: String, reason: LicenseReason) async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let manager = try manager()
        await manager.start()
        transport.answers["validate"] = .body(refusedBody(rawReason))

        try await manager.refresh()

        #expect(manager.state.refusalReason == reason)
        #expect(try store.load()?.licenseFile == nil)

        transport.goOffline()
        await manager.start()
        #expect(manager.state.refusalReason == reason)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshOfflineKeepsTheLicenseOfTheFileAndThrows() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let manager = try manager()
        await manager.start()
        transport.goOffline()

        await #expect(throws: SeatifyError.network(URLError(.notConnectedToInternet))) {
            try await manager.refresh()
        }

        #expect(try licensed(manager).verifiedAt == TestServer.now)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshOfflineWithoutAFileIsUnverified() async throws {
        try storeLicense()
        let manager = try manager(algorithm: nil)
        await manager.start()
        _ = try licensed(manager)
        transport.goOffline()

        await #expect(throws: SeatifyError.network(URLError(.notConnectedToInternet))) {
            try await manager.refresh()
        }

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshWithAFailedCheckOutKeepsTheOldFile() async throws {
        let file = files.certificate(algorithm: .plain)
        try storeLicense(file: file)
        let manager = try manager()
        await manager.start()
        transport.answers["check-out"] = .offline

        try await manager.refresh()

        #expect(try licensed(manager).licenseFileExpiresAt == Self.fileExpiry)
        #expect(try store.load()?.licenseFile == file)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshWithoutAStoredLicenseSendsNoRequest() async throws {
        let manager = try manager()

        try await manager.refresh()

        #expect(transport.paths.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshThatCannotBeStoredIsItsOwnState() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let manager = try manager()
        await manager.start()
        keychain.failingStatus[.update] = errSecInteractionNotAllowed

        await #expect(throws: SeatifyError.storageUnavailable(status: errSecInteractionNotAllowed)) {
            try await manager.refresh()
        }

        #expect(manager.state == .storageUnavailable(status: errSecInteractionNotAllowed))
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [3_600.0, -3_600.0])
    func theSignedDateSetsTheLatestSeenTime(offset: TimeInterval) async throws {
        try storeLicense(latestSeenAt: TestServer.now.addingTimeInterval(offset))
        let manager = try manager()

        await manager.start()

        #expect(try store.load()?.latestSeenAt == TestServer.now)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aClockSetToTheLatestSeenTimeBeforeEachStartStillUsesUpTheFile() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.goOffline()

        for _ in 0..<3 {
            clock.now = try #require(try store.load()?.latestSeenAt)
            let manager = try manager()
            await manager.start()
            _ = try licensed(manager)

            let runEnd = clock.now.addingTimeInterval(11 * 86_400)
            await waitUntil { !clock.sleepDeadlines.isEmpty }
            clock.advance(to: runEnd)
            await waitUntil { (try? store.load()?.latestSeenAt) == runEnd }
            if case .licensed = manager.state {
                await manager.stop()
            }
        }

        clock.now = try #require(try store.load()?.latestSeenAt)
        let manager = try manager()
        await manager.start()
        #expect(manager.state == .unverified(.licenseFileExpired(expiresAt: Self.fileExpiry)))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aStartWithTheClockOfAnEarlierStartIsUnverified() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.goOffline()
        let firstRun = try manager()
        await firstRun.start()
        await waitUntil { !clock.sleepDeadlines.isEmpty }
        clock.advance(to: TestServer.now.addingTimeInterval(2 * 3_600))
        await waitUntil { (try? store.load()?.latestSeenAt) == TestServer.now.addingTimeInterval(2 * 3_600) }
        await firstRun.stop()

        clock.now = TestServer.now
        let secondRun = try manager()
        await secondRun.start()

        #expect(secondRun.state == .unverified(.clockMovedBack(latestSeenAt: TestServer.now.addingTimeInterval(2 * 3_600))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aClockSetBackDuringARunDoesNotMoveTheTimeBack() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.goOffline()
        let manager = try manager()
        await manager.start()
        await waitUntil { !clock.sleepDeadlines.isEmpty }

        clock.now = TestServer.now.addingTimeInterval(-86_400)
        clock.uptime += 600
        await manager.stop()

        #expect(try store.load()?.latestSeenAt == TestServer.now.addingTimeInterval(600))
    }

    // MARK: state updates

    @available(macOS 14, iOS 17, *)
    @Test func stateUpdatesStartWithTheCurrentStateAndGiveEachNewState() async throws {
        try storeLicense()
        let manager = try manager(algorithm: nil)
        var updates = manager.stateUpdates.makeAsyncIterator()

        #expect(await updates.next() == .loading)
        await manager.start()
        #expect(try await updates.next() == .licensed(licensed(manager)))
        try await manager.release()
        #expect(await updates.next() == .unlicensed)
    }

    @available(macOS 14, iOS 17, *)
    @Test func theDefaultSessionStopsWaitingAfterFifteenSeconds() throws {
        let manager = try LicenseManager(
            productID: TestServer.productID,
            publishableKey: "sfy_pk_test",
            signingKeyID: TestServer.keyID,
            signingKeys: [TestServer.keyID: server.publicKey],
            licenseFileAlgorithm: nil
        )

        let transport = try #require(manager.client.transport as? URLSessionTransport)
        #expect(transport.session.configuration.timeoutIntervalForRequest == 15)
    }

    // MARK: release

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [
        releasedBody,
        #"{"released":false,"reason":"not_claimed"}"#,
        #"{"released":false,"reason":"license_not_found"}"#,
        #"{"released":false,"reason":"release_not_allowed"}"#,
    ])
    func aReleaseRemovesTheStoredLicense(body: String) async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.answers["release"] = .body(body)
        let manager = try manager()
        await manager.start()

        try await manager.release()

        #expect(manager.state == .unlicensed)
        #expect(try store.load() == nil)
        #expect(keychain.items.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anotherRefusedReleaseThrowsAndKeepsTheLicense() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        transport.answers["release"] = .body(#"{"released":false,"reason":"product_mismatch"}"#)
        let manager = try manager()
        await manager.start()

        await #expect(throws: SeatifyError.licenseRefused(reason: .productMismatch)) {
            try await manager.release()
        }

        _ = try licensed(manager)
        #expect(try store.load()?.licenseKey == Self.licenseKey)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aReleaseOfflineThrowsAndKeepsTheLicense() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let manager = try manager()
        await manager.start()
        transport.goOffline()

        await #expect(throws: SeatifyError.network(URLError(.notConnectedToInternet))) {
            try await manager.release()
        }

        _ = try licensed(manager)
        #expect(try store.load()?.licenseKey == Self.licenseKey)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aReleaseWithoutAStoredLicenseSendsNoRequest() async throws {
        let manager = try manager()

        try await manager.release()

        #expect(transport.paths.isEmpty)
    }

    // MARK: trials

    static let trialExpiry = LicenseClient.parseRFC3339("2027-01-29T08:00:00Z")

    func storeTrial(file: String? = nil, user: LicenseUser? = Self.user) throws {
        try store.save(StoredLicense(licenseKey: Self.licenseKey, user: user, latestSeenAt: TestServer.now, licenseFile: file, trial: true))
    }

    @available(macOS 14, iOS 17, *)
    func trial(_ manager: LicenseManager) throws -> LicenseManager.License {
        guard case .trial(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            throw SeatifyError.unreadableAnswer
        }
        return license
    }

    @available(macOS 14, iOS 17, *)
    func trialEnded(_ manager: LicenseManager) throws -> LicenseManager.License {
        guard case .trialEnded(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            throw SeatifyError.unreadableAnswer
        }
        return license
    }

    @available(macOS 14, iOS 17, *)
    @Test func aTrialStartStoresTheKeyTheUserAndTheFile() async throws {
        let file = files.certificate(trialContents(), algorithm: .plain)
        transport.answers["start-trial"] = .body(trialStartBody(trialBody()))
        transport.answers["check-out"] = .body(checkOutBody(file))
        let manager = try manager()

        try await manager.startTrial(user: Self.user)

        let license = try trial(manager)
        #expect(transport.paths == ["start-trial", "check-out"])
        #expect(license.licenseKey == Self.licenseKey)
        #expect(license.user == Self.user)
        #expect(license.expiresAt == Self.trialExpiry)
        #expect(license.licenseFileExpiresAt == Self.fileExpiry)
        #expect(try store.load() == StoredLicense(
            licenseKey: Self.licenseKey,
            user: Self.user,
            latestSeenAt: TestServer.now,
            licenseFile: file,
            trial: true
        ))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aSecondTrialStartKeepsTheStoredUser() async throws {
        try storeTrial()
        transport.answers["start-trial"] = .body(trialStartBody(trialBody()))
        let manager = try manager()

        try await manager.startTrial()

        #expect(try trial(manager).user == Self.user)
        #expect(try store.load()?.user == Self.user)
        #expect(transport.paths == ["start-trial", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func anEndedTrialStoresTheKeyWithoutAFile() async throws {
        transport.answers["start-trial"] = .body(trialStartBody(trialEndedBody))
        let manager = try manager()

        try await manager.startTrial(user: Self.user)

        let license = try trialEnded(manager)
        #expect(license.status == .expired)
        #expect(license.expired)
        #expect(license.expiresAt == LicenseClient.parseRFC3339("2027-01-01T00:00:00Z"))
        #expect(license.licenseFileExpiresAt == nil)
        #expect(transport.paths == ["start-trial"])
        let stored = try store.load()
        #expect(stored?.licenseKey == Self.licenseKey)
        #expect(stored?.licenseFile == nil)
        #expect(stored?.trial == true)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aSuspendedTrialStoresTheKeyAndIsRefused() async throws {
        transport.answers["start-trial"] = .body(trialStartBody(trialSuspendedBody))
        let manager = try manager()

        try await manager.startTrial()

        #expect(manager.state.refusalReason == .suspended)
        #expect(transport.paths == ["start-trial"])
        #expect(try store.load()?.licenseKey == Self.licenseKey)
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [("trial_not_enabled", LicenseReason.trialNotEnabled), ("trial_limit_reached", .trialLimitReached)])
    func aRefusedTrialStartThrowsAndStoresNothing(rawReason: String, reason: LicenseReason) async throws {
        transport.answers["start-trial"] = .body(trialRefusedBody(rawReason))
        let manager = try manager()
        await manager.start()

        await #expect(throws: SeatifyError.licenseRefused(reason: reason)) {
            try await manager.startTrial()
        }

        #expect(manager.state == .unlicensed)
        #expect(try store.load() == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aTrialStartWithAStoredLicenseThatIsNotATrialThrows() async throws {
        let file = files.certificate(algorithm: .plain)
        try storeLicense(file: file)
        transport.answers["start-trial"] = .body(trialStartBody(trialBody()))
        let manager = try manager()

        await #expect(throws: SeatifyError.licenseAlreadyStored) {
            try await manager.startTrial()
        }

        #expect(transport.paths.isEmpty)
        #expect(manager.state == .loading)
        #expect(try store.load()?.licenseFile == file)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aStartFromATrialFileIsATrialWithoutTheNetwork() async throws {
        try storeLicense(file: files.certificate(trialContents(), algorithm: .plain))
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(try trial(manager).expiresAt == Self.trialExpiry)
        #expect(try store.load()?.trial == true)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aStartOfflineAfterTheEndOfTheTrialIsTrialEnded() async throws {
        try storeTrial(file: files.certificate(trialContents(), algorithm: .plain))
        transport.goOffline()
        clock.now = Self.trialExpiry!.addingTimeInterval(1)
        let manager = try manager()

        await manager.start()

        let license = try trialEnded(manager)
        #expect(license.status == .expired)
        #expect(license.licenseFileExpiresAt == Self.fileExpiry)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationThatAnswersExpiredEndsTheTrialAndRemovesTheFile() async throws {
        try storeTrial(file: files.certificate(trialContents(), algorithm: .plain))
        transport.answers["validate"] = .body(trialBody())
        let manager = try manager()
        await manager.start()
        _ = try trial(manager)
        transport.answers["validate"] = .body(trialEndedBody)

        try await manager.refresh()

        #expect(try trialEnded(manager).licenseFileExpiresAt == nil)
        #expect(try store.load()?.licenseKey == Self.licenseKey)
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationOfAPaidKeyReplacesTheTrial() async throws {
        try storeTrial(file: files.certificate(trialContents(), algorithm: .plain))
        let manager = try manager()

        try await manager.activate(licenseKey: Self.licenseKey)

        _ = try licensed(manager)
        #expect(try store.load()?.trial == false)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationOfATrialKeyIsATrial() async throws {
        transport.answers["claim"] = .body(trialBody())
        let manager = try manager()

        try await manager.activate(licenseKey: Self.licenseKey)

        _ = try trial(manager)
        #expect(try store.load()?.trial == true)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aReleaseOfATrialRemovesItWithoutARequest() async throws {
        try storeTrial(file: files.certificate(trialContents(), algorithm: .plain))
        transport.goOffline()
        let manager = try manager()
        await manager.start()
        _ = try trial(manager)

        try await manager.release()

        #expect(manager.state == .unlicensed)
        #expect(!transport.paths.contains("release"))
        #expect(keychain.items.isEmpty)
    }

    // MARK: import

    @available(macOS 14, iOS 17, *)
    @Test func anImportWithAValidFileIsLicensedAndValidatesRightAfterItReturns() async throws {
        let file = files.certificate(algorithm: .plain)
        let manager = try manager()

        try await manager.importLicense(licenseKey: "  atlas-7ab34-bamj7-sb9h4-qxjtt\n", user: Self.user, licenseFile: file)

        let license = try licensed(manager)
        #expect(transport.paths.isEmpty)
        #expect(license.licenseKey == Self.licenseKey)
        #expect(license.user == Self.user)
        #expect(license.verifiedAt == TestServer.now)
        #expect(license.licenseFileExpiresAt == Self.fileExpiry)
        #expect(try store.load() == StoredLicense(
            licenseKey: Self.licenseKey,
            user: Self.user,
            latestSeenAt: TestServer.now,
            licenseFile: file
        ))
        await waitUntil { transport.paths == ["validate", "check-out"] }
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportWithoutANetworkIsLicensed() async throws {
        let file = files.certificate(LicenseFileFactory.deviceContents, algorithm: .encrypted, keyFingerprint: LicenseFileFactory.fingerprint)
        transport.goOffline()
        clock.now = TestServer.now.addingTimeInterval(86_400)
        let manager = try manager(algorithm: .encrypted)

        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: file)

        #expect(try licensed(manager).licenseFileExpiresAt == Self.fileExpiry)
        #expect(try store.load()?.licenseFile == file)
        #expect(try store.load()?.latestSeenAt == clock.now)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportOfATrialFileIsATrial() async throws {
        let manager = try manager()

        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(trialContents(), algorithm: .plain))

        #expect(try trial(manager).expiresAt == Self.trialExpiry)
        #expect(try store.load()?.trial == true)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportUnderAPolicyWithHeartbeatsSendsTheFirstHeartbeat() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.heartbeat = #"{"required":true,"interval_seconds":3600,"grace_seconds":1800}"#
        transport.answers["heartbeat"] = .body(validBody.replacingOccurrences(
            of: #""process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":null}"#,
            with: #""process_heartbeat":{"tracked":false,"interval_seconds":null,"grace_seconds":null}"#
        ))
        let manager = try manager()

        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(contents, algorithm: .plain))

        _ = try licensed(manager)
        #expect(transport.paths == ["heartbeat"])
        #expect(try store.load()?.heartbeatInterval == 3_600)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportUnderAPolicyWithHeartbeatsWithoutANetworkIsUnverified() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.heartbeat = #"{"required":true,"interval_seconds":3600,"grace_seconds":1800}"#
        transport.goOffline()
        let manager = try manager()

        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(contents, algorithm: .plain))

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        #expect(try store.load()?.licenseKey == Self.licenseKey)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportUnderAPolicyWithProcessesSpawns() async throws {
        let contents = LicenseFileFactory.Contents(processHeartbeat: #"{"tracked":true,"interval_seconds":300,"grace_seconds":120}"#)
        transport.answers["processes/spawn"] = .body(LicenseManagerScheduleTests.spawnedWithoutHeartbeatsBody)
        let manager = try manager()

        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(contents, algorithm: .plain))

        _ = try licensed(manager)
        #expect(transport.paths == ["processes/spawn"])
        #expect(try store.load()?.processHeartbeatInterval == 300)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportUnderAPolicyWithProcessesWithoutANetworkIsUnverified() async throws {
        let contents = LicenseFileFactory.Contents(processHeartbeat: #"{"tracked":true,"interval_seconds":300,"grace_seconds":120}"#)
        transport.goOffline()
        let manager = try manager()

        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(contents, algorithm: .plain))

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        #expect(try store.load()?.licenseKey == Self.licenseKey)
        #expect(try store.load()?.processHeartbeatInterval == 300)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportOfAFileOfAnotherDeviceThrowsAndStoresNothing() async throws {
        let file = files.certificate(LicenseFileFactory.Contents(fingerprintHash: LicenseFileFactory.sha256Hex("other-device")), algorithm: .plain)
        let manager = try manager()

        await #expect(throws: SeatifyError.invalidLicenseFile) {
            try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: file)
        }

        #expect(manager.state == .loading)
        #expect(keychain.items.isEmpty)
        #expect(transport.paths.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportWithAnotherLicenseKeyThrows() async throws {
        let manager = try manager()

        await #expect(throws: SeatifyError.invalidLicenseFile) {
            try await manager.importLicense(licenseKey: "ATLAS-AAAAA-BBBBB-CCCCC-DDDDD", licenseFile: files.certificate(algorithm: .plain))
        }

        #expect(keychain.items.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportWithoutAnAlgorithmThrows() async throws {
        let manager = try manager(algorithm: nil)

        await #expect(throws: SeatifyError.invalidLicenseFile) {
            try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(algorithm: .plain))
        }

        #expect(keychain.items.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportOfAnExpiredFileThrows() async throws {
        clock.now = Self.fileExpiry.addingTimeInterval(1)
        let manager = try manager()

        await #expect(throws: SeatifyError.licenseFileExpired(expiresAt: Self.fileExpiry)) {
            try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(algorithm: .plain))
        }

        #expect(keychain.items.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportAfterTheClockMovedBackThrows() async throws {
        let latestSeenAt = TestServer.now.addingTimeInterval(7 * 86_400)
        let manager = try manager()

        await #expect(throws: SeatifyError.clockMovedBack(latestSeenAt: latestSeenAt)) {
            try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(algorithm: .plain), latestSeenAt: latestSeenAt)
        }

        #expect(keychain.items.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportKeepsALaterLatestSeenTime() async throws {
        let latestSeenAt = TestServer.now.addingTimeInterval(200)
        let manager = try manager()

        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(algorithm: .plain), latestSeenAt: latestSeenAt)

        _ = try licensed(manager)
        #expect(try store.load()?.latestSeenAt == latestSeenAt)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportOfAFileThatShowsAnExpiredLicenseIsRefused() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.licenseExpiresAt = "2027-01-01T00:00:00Z"
        let manager = try manager()

        await #expect(throws: SeatifyError.licenseRefused(reason: .expired)) {
            try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(contents, algorithm: .plain))
        }

        #expect(keychain.items.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportWhenALicenseIsStoredThrows() async throws {
        try storeLicense()
        let manager = try manager()

        await #expect(throws: SeatifyError.licenseAlreadyStored) {
            try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(algorithm: .plain))
        }

        #expect(manager.state == .loading)
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anImportThatCannotBeStoredThrowsAndKeepsTheState() async throws {
        keychain.failingStatus[.update] = errSecInteractionNotAllowed
        let manager = try manager()

        await #expect(throws: SeatifyError.storageUnavailable(status: errSecInteractionNotAllowed)) {
            try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(algorithm: .plain))
        }

        #expect(manager.state == .loading)
    }

    // MARK: forget

    @available(macOS 14, iOS 17, *)
    @Test func forgetRemovesTheLicenseWithoutARequest() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let manager = try manager()
        await manager.start()
        _ = try licensed(manager)
        await waitUntil { transport.paths == ["validate", "check-out"] }

        try await manager.forget()

        #expect(manager.state == .unlicensed)
        #expect(transport.paths == ["validate", "check-out"])
        #expect(keychain.items.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func forgetRemovesAStoredLicenseThatCannotBeRead() async throws {
        keychain.put(
            Data(#"{"version":2,"licenseKey":"KEY","latestSeenAt":0}"#.utf8),
            for: InMemoryKeychain.id(of: store.query(usesDataProtectionKeychain: true))
        )
        let manager = try manager()
        await manager.start()
        #expect(manager.state == .storageUnavailable(status: errSecDecode))

        try await manager.forget()

        #expect(manager.state == .unlicensed)
        #expect(keychain.items.isEmpty)
        try await manager.importLicense(licenseKey: Self.licenseKey, licenseFile: files.certificate(algorithm: .plain))
        _ = try licensed(manager)
    }

    @available(macOS 14, iOS 17, *)
    @Test func forgetThatCannotDeleteIsStorageUnavailable() async throws {
        try storeLicense()
        keychain.failingStatus[.delete] = errSecInteractionNotAllowed
        let manager = try manager()

        await #expect(throws: SeatifyError.storageUnavailable(status: errSecInteractionNotAllowed)) {
            try await manager.forget()
        }

        #expect(manager.state == .storageUnavailable(status: errSecInteractionNotAllowed))
        #expect(try store.load()?.licenseKey == Self.licenseKey)
    }

    // MARK: the stored license

    @available(macOS 14, iOS 17, *)
    @Test func theStoredLicenseIsUnknownBeforeStartAndAfterForget() async throws {
        try storeLicense()
        let manager = try manager(algorithm: nil)
        #expect(manager.storedLicenseKey == nil)
        #expect(manager.storedUser == nil)

        await manager.start()
        #expect(manager.storedLicenseKey == Self.licenseKey)
        #expect(manager.storedUser == Self.user)

        try await manager.forget()
        #expect(manager.storedLicenseKey == nil)
        #expect(manager.storedUser == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aReleasedDeviceIsActivatedAgainWithTheStoredLicense() async throws {
        try storeLicense()
        transport.answers["validate"] = .body(refusedBody("not_claimed"))
        let manager = try manager(algorithm: nil)
        await manager.start()
        #expect(manager.state.refusalReason == .notClaimed)
        #expect(manager.storedLicenseKey == Self.licenseKey)
        #expect(manager.storedUser == Self.user)

        let licenseKey = try #require(manager.storedLicenseKey)
        try await manager.activate(licenseKey: licenseKey, user: manager.storedUser)

        _ = try licensed(manager)
        #expect(transport.paths == ["validate", "claim"])
        #expect(try transport.sentKeys() == [Self.licenseKey, Self.licenseKey])
        #expect(try store.load()?.user == Self.user)
    }

    @available(macOS 14, iOS 17, *)
    @Test func theStoredLicenseIsKnownWhenTheLicenseIsNotVerified() async throws {
        try storeLicense()
        transport.goOffline()
        let manager = try manager(algorithm: nil)

        await manager.start()

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        #expect(manager.storedLicenseKey == Self.licenseKey)
        #expect(manager.storedUser == Self.user)
    }

    @available(macOS 14, iOS 17, *)
    @Test func theStoredLicenseIsKnownWhenTheTrialHasEnded() async throws {
        try storeTrial()
        transport.answers["validate"] = .body(trialEndedBody)
        let manager = try manager(algorithm: nil)

        await manager.start()

        _ = try trialEnded(manager)
        #expect(manager.storedLicenseKey == Self.licenseKey)
        #expect(manager.storedUser == Self.user)
    }

    @available(macOS 14, iOS 17, *)
    @Test func theStoredLicenseIsUnknownWhenTheKeychainFails() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let manager = try manager()
        await manager.start()
        keychain.failingStatus[.update] = errSecInteractionNotAllowed

        try? await manager.refresh()

        #expect(manager.state == .storageUnavailable(status: errSecInteractionNotAllowed))
        #expect(manager.storedLicenseKey == nil)
        #expect(manager.storedUser == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationOfAnotherKeyChangesTheStoredLicense() async throws {
        try storeLicense()
        let manager = try manager(algorithm: nil)
        await manager.start()
        let user = LicenseUser(externalRef: "user-7")

        try await manager.activate(licenseKey: " other-key ", user: user)

        #expect(manager.storedLicenseKey == "OTHER-KEY")
        #expect(manager.storedUser == user)
    }

    // MARK: the last error

    @available(macOS 14, iOS 17, *)
    @Test func aStartOfflineFromAValidFileKeepsTheErrorOfTheValidation() async throws {
        try storeLicense(file: files.certificate(algorithm: .plain))
        let answers = transport.answers
        transport.goOffline()
        let manager = try manager()

        await manager.start()
        #expect(manager.lastError == nil)

        await waitUntil { manager.lastError == .network(URLError(.notConnectedToInternet)) }
        _ = try licensed(manager)
        #expect(transport.paths == ["validate"])

        transport.answers = answers
        try await manager.refresh()
        #expect(manager.lastError == nil)
        _ = try licensed(manager)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationWhoseCheckOutFailsKeepsTheErrorOfTheCheckOut() async throws {
        try storeLicense()
        transport.answers["check-out"] = .offline
        let manager = try manager()

        await manager.start()

        _ = try licensed(manager)
        #expect(transport.paths == ["validate", "check-out"])
        #expect(manager.lastError == .network(URLError(.notConnectedToInternet)))

        transport.answers["check-out"] = .body(checkOutBody(checkedOutFile))
        try await manager.refresh()
        #expect(manager.lastError == nil)
        #expect(try licensed(manager).licenseFileExpiresAt == Self.fileExpiry)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aCheckedOutFileThatFailsItsChecksIsTheLastError() async throws {
        try storeLicense()
        var contents = LicenseFileFactory.Contents()
        contents.keyHash = LicenseFileFactory.sha256Hex("OTHER-KEY")
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(contents, algorithm: .plain)))
        let manager = try manager()

        await manager.start()

        _ = try licensed(manager)
        #expect(manager.lastError == .invalidLicenseFile)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefusalClearsTheError() async throws {
        try storeLicense()
        let answers = transport.answers
        transport.goOffline()
        let manager = try manager(algorithm: nil)
        await manager.start()
        #expect(manager.lastError == .network(URLError(.notConnectedToInternet)))

        transport.answers = answers
        transport.answers["validate"] = .body(suspendedBody)
        try await manager.refresh()

        #expect(manager.state.refusalReason == .suspended)
        #expect(manager.lastError == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationThatFailsDoesNotSetTheError() async throws {
        transport.goOffline()
        let manager = try manager()
        await manager.start()

        await #expect(throws: SeatifyError.network(URLError(.notConnectedToInternet))) {
            try await manager.activate(licenseKey: Self.licenseKey)
        }

        #expect(manager.lastError == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aReleaseClearsTheError() async throws {
        try storeLicense()
        let answers = transport.answers
        transport.goOffline()
        let manager = try manager(algorithm: nil)
        await manager.start()
        #expect(manager.lastError != nil)

        transport.answers = answers
        try await manager.release()

        #expect(manager.lastError == nil)
        #expect(manager.state == .unlicensed)
    }

    // MARK: order

    @available(macOS 14, iOS 17, *)
    @Test func callsRunOneAtATime() async throws {
        try storeLicense()
        transport.delays["validate"] = 0.1
        let manager = try manager(algorithm: nil)
        await manager.start()

        let refresh = Task { try await manager.refresh() }
        while transport.paths.count < 2 {
            await Task.yield()
        }
        let release = Task { try await manager.release() }
        try await refresh.value
        try await release.value

        #expect(transport.paths == ["validate", "validate", "release"])
        #expect(manager.state == .unlicensed)
    }
}

// The schedule sleeps until a test moves the clock forward with advance(to:). Setting now changes
// only the clock of the device, as a user does. advance(to:) also moves the uptime.
final class TestClock: ScheduleClock, @unchecked Sendable {
    private struct Sleeper {
        let deadline: Date
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var date: Date
    private var elapsed: TimeInterval = 0
    private var sleepers: [UUID: Sleeper] = [:]
    private var cancelled: Set<UUID> = []

    init(_ date: Date) {
        self.date = date
    }

    var now: Date {
        get { locked { date } }
        set { locked { date = newValue } }
    }

    var uptime: TimeInterval {
        get { locked { elapsed } }
        set { locked { elapsed = newValue } }
    }

    var sleepDeadlines: [Date] {
        locked { sleepers.values.map(\.deadline).sorted() }
    }

    func sleep(for seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let isCancelled = locked {
                    if cancelled.contains(id) {
                        return true
                    }
                    sleepers[id] = Sleeper(deadline: date.addingTimeInterval(seconds), continuation: continuation)
                    return false
                }
                if isCancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let sleeper = locked {
                cancelled.insert(id)
                return sleepers.removeValue(forKey: id)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(to newDate: Date) {
        let woken = locked {
            elapsed += newDate.timeIntervalSince(date)
            date = newDate
            let due = sleepers.filter { $0.value.deadline <= newDate }
            for id in due.keys {
                sleepers[id] = nil
            }
            return Array(due.values)
        }
        for sleeper in woken {
            sleeper.continuation.resume()
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// Each endpoint has its own answer, and a test can change an answer between two calls.
final class RoutingTransport: HTTPTransport, @unchecked Sendable {
    enum Answer {
        case body(String)
        case offline
        case status(Int, headers: [String: String])
        case failure(any Error)
    }

    private let lock = NSLock()
    private var storedAnswers: [String: Answer] = [:]
    private var storedDelays: [String: TimeInterval] = [:]
    private var sentRequests: [URLRequest] = []
    var server: TestServer?

    var answers: [String: Answer] {
        get { locked { storedAnswers } }
        set { locked { storedAnswers = newValue } }
    }

    var delays: [String: TimeInterval] {
        get { locked { storedDelays } }
        set { locked { storedDelays = newValue } }
    }

    var requests: [URLRequest] {
        locked { sentRequests }
    }

    var paths: [String] {
        locked { sentRequests.map { Self.route(of: $0) } }
    }

    func goOffline() {
        locked {
            for path in storedAnswers.keys {
                storedAnswers[path] = .offline
            }
        }
    }

    func sentKeys() throws -> [String] {
        try locked { sentRequests }.map { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            return body?["key"] as? String ?? ""
        }
    }

    // The License API has a heartbeat for licenses and one for processes. A process endpoint is
    // named with its folder, such as processes/heartbeat.
    static func route(of request: URLRequest) -> String {
        let url = request.url!
        let folder = url.deletingLastPathComponent().lastPathComponent
        return folder == "processes" ? "processes/\(url.lastPathComponent)" : url.lastPathComponent
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = Self.route(of: request)
        let (answer, delay) = locked {
            sentRequests.append(request)
            return (storedAnswers[path], storedDelays[path])
        }
        if let delay {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        switch answer {
        case .body(let body):
            return try await server!.transport(body: body).send(request)
        case .status(let status, let headers):
            return (Data(), TestServer.response(to: request, status: status, headers: headers))
        case .failure(let error):
            throw error
        case .offline, nil:
            throw URLError(.notConnectedToInternet)
        }
    }

    private func locked<Value>(_ body: () throws -> Value) rethrows -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

func checkOutBody(_ certificate: String) -> String {
    let body: [String: Any] = [
        "valid": true,
        "reason": NSNull(),
        "certificate": certificate,
        "issued": LicenseFileFactory.issuedAt,
        "expires_at": LicenseFileFactory.expiresAt,
        "ttl": 2_592_000,
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
}

func refusedBody(_ reason: String) -> String {
    suspendedBody.replacingOccurrences(of: #""reason":"suspended""#, with: #""reason":"\#(reason)""#)
}

let untrackedValidBody = validBody
    .replacingOccurrences(of: #""heartbeat":{"required":true,"interval_seconds":3600,"grace_seconds":1800}"#, with: #""heartbeat":{"required":false,"interval_seconds":null,"grace_seconds":null}"#)
    .replacingOccurrences(of: #""process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":null}"#, with: #""process_heartbeat":{"tracked":false,"interval_seconds":null,"grace_seconds":null}"#)

func trialContents(expiresAt: String = "2027-01-29T08:00:00Z") -> LicenseFileFactory.Contents {
    var contents = LicenseFileFactory.Contents()
    contents.licenseExpiresAt = expiresAt
    contents.trial = true
    return contents
}

func trialBody(expiresAt: String = "2027-01-29T08:00:00Z") -> String {
    untrackedValidBody.replacingOccurrences(
        of: #""expires_at":"2026-12-20T00:00:00Z","activated_at":"2026-01-22T01:50:56Z"}"#,
        with: #""expires_at":"\#(expiresAt)","activated_at":"2027-01-15T08:00:00Z","trial":true}"#
    )
}

func trialStartBody(_ check: String, key: String = LicenseFileFactory.licenseKey) -> String {
    String(check.dropLast()) + #","key":"\#(key)"}"#
}

func trialRefusedBody(_ reason: String) -> String {
    #"{"valid":false,"status":null,"expired":false,"reason":"\#(reason)","license":null,"entitlements":[],"limits":null,"device":null,"heartbeat":null,"process":null,"process_heartbeat":null,"key":null}"#
}

let trialEndedBody = #"""
{"valid":false,"status":"expired","expired":true,"reason":"expired","license":{"id":"lic00000000000001","name":null,"expires_at":"2027-01-01T00:00:00Z","activated_at":"2026-12-18T00:00:00Z","trial":true},"entitlements":[],"limits":{"max_devices":1,"max_seats":null,"max_processes":null},"device":{"id":"dev00000000000001","expires_at":null},"heartbeat":{"required":false,"interval_seconds":null,"grace_seconds":null},"process":null,"process_heartbeat":{"tracked":false,"interval_seconds":null,"grace_seconds":null}}
"""#

let trialSuspendedBody = suspendedBody.replacingOccurrences(of: #""activated_at":null}"#, with: #""activated_at":null,"trial":true}"#)
