import Foundation
import Testing
@testable import Seatify

@MainActor
@Suite struct LicenseManagerScheduleTests {
    static let t0 = TestServer.now
    static let day: TimeInterval = 86_400
    static let requiredHeartbeat = #""heartbeat":{"required":true,"interval_seconds":3600,"grace_seconds":1800}"#
    static let noHeartbeat = #""heartbeat":{"required":false,"interval_seconds":null,"grace_seconds":null}"#
    static let trackedProcess = #""process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":null}"#
    static let untrackedProcess = #""process_heartbeat":{"tracked":false,"interval_seconds":null,"grace_seconds":null}"#
    static let spawnedWithoutHeartbeatsBody = spawnedBody.replacingOccurrences(of: requiredHeartbeat, with: noHeartbeat)
    static let validWithoutHeartbeatsBody = validBody.replacingOccurrences(of: requiredHeartbeat, with: noHeartbeat)
    static let validWithoutProcessesBody = validBody.replacingOccurrences(of: trackedProcess, with: untrackedProcess)

    let server = TestServer()
    let files = LicenseFileFactory()
    let keychain = InMemoryKeychain()
    let clock = TestClock(TestServer.now)
    let transport = RoutingTransport()
    let network = TestNetworkMonitor()

    init() {
        transport.server = server
        transport.answers = [
            "claim": .body(validBody),
            "validate": .body(validBody),
            "check-out": .body(checkOutBody(files.certificate(algorithm: .plain))),
            "heartbeat": .body(validBody),
            "release": .body(releasedBody),
            "processes/spawn": .body(spawnedBody),
            "processes/heartbeat": .body(spawnedBody),
            "processes/exit": .body(exitedBody),
        ]
    }

    @available(macOS 14, iOS 17, *)
    func manager(algorithm: LicenseFileAlgorithm? = .plain, retryInterval: TimeInterval = 3_600) throws -> LicenseManager {
        var signingKeys = files.signingKeys
        signingKeys[TestServer.keyID] = server.publicKey
        return LicenseManager(
            client: try server.client(maximumClockSkew: nil, transport: transport),
            signingKeys: signingKeys,
            licenseFileAlgorithm: algorithm,
            retryInterval: retryInterval,
            store: store,
            clock: clock,
            networkMonitor: network
        )
    }

    var store: LicenseStore {
        LicenseStore(productID: TestServer.productID, accessGroup: nil, items: keychain)
    }

    func storeLicense(withFile: Bool = true, heartbeatInterval: Int? = 3_600, processHeartbeatInterval: Int? = 300) throws {
        try store.save(StoredLicense(
            licenseKey: LicenseFileFactory.licenseKey,
            user: nil,
            latestSeenAt: Self.t0,
            licenseFile: withFile ? files.certificate(algorithm: .plain) : nil,
            heartbeatInterval: heartbeatInterval,
            processHeartbeatInterval: processHeartbeatInterval
        ))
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

    func waitForSleep(until deadline: Date, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil({ clock.sleepDeadlines == [deadline] }, sourceLocation: sourceLocation)
    }

    // MARK: start and activation

    @available(macOS 14, iOS 17, *)
    @Test func aStartFromTheFileSendsAHeartbeatAndSpawnsBeforeItReturns() async throws {
        try storeLicense()
        let manager = try manager()

        await manager.start()

        #expect(transport.paths == ["heartbeat", "processes/spawn"])
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationSpawnsAndStoresTheIntervals() async throws {
        let manager = try manager()

        try await manager.activate(licenseKey: LicenseFileFactory.licenseKey)

        #expect(transport.paths == ["claim", "check-out", "processes/spawn"])
        let stored = try store.load()
        #expect(stored?.heartbeatInterval == 3_600)
        #expect(stored?.processHeartbeatInterval == 300)
    }

    @available(macOS 14, iOS 17, *)
    @Test func anActivationOverTheProcessLimitIsRefusedWithoutAnError() async throws {
        transport.answers["processes/spawn"] = .body(processLimitReachedBody)
        let manager = try manager()

        try await manager.activate(licenseKey: LicenseFileFactory.licenseKey)

        #expect(manager.state.refusalReason == .processLimitReached)
        #expect(try store.load()?.licenseKey == LicenseFileFactory.licenseKey)
    }

    // MARK: the schedule

    @available(macOS 14, iOS 17, *)
    @Test func eachHeartbeatIsSentATenthOfItsIntervalEarly() async throws {
        try storeLicense()
        let manager = try manager()

        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        #expect(transport.paths == ["heartbeat", "processes/spawn", "validate", "check-out"])

        clock.advance(to: Self.t0.addingTimeInterval(270))
        await waitForSleep(until: Self.t0.addingTimeInterval(540))
        #expect(transport.paths.last == "processes/heartbeat")

        clock.advance(to: Self.t0.addingTimeInterval(3_540))
        await waitForSleep(until: Self.t0.addingTimeInterval(3_810))
        #expect(transport.paths.suffix(2) == ["heartbeat", "processes/heartbeat"])
        #expect(transport.paths.count == 7)
    }

    @available(macOS 14, iOS 17, *)
    @Test func theScheduleSleepsAtMostAnHour() async throws {
        transport.answers["validate"] = .body(untrackedValidBody)
        try storeLicense(heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager()

        await manager.start()

        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))
        #expect(transport.paths == ["validate", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func theLicenseIsValidatedAgainAfterTheRefreshInterval() async throws {
        transport.answers["validate"] = .body(untrackedValidBody)
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager(algorithm: nil, retryInterval: 600)
        await manager.start()
        #expect(transport.paths == ["validate"])

        let refreshTime = Self.t0.addingTimeInterval(7 * Self.day)
        clock.advance(to: refreshTime)
        await waitForSleep(until: refreshTime.addingTimeInterval(3_600))
        #expect(transport.paths == ["validate", "validate"])

        transport.goOffline()
        let secondRefreshTime = refreshTime.addingTimeInterval(7 * Self.day)
        clock.advance(to: secondRefreshTime)
        await waitForSleep(until: secondRefreshTime.addingTimeInterval(600))
        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRunningTrialEndsAtItsExpiryWithoutARequest() async throws {
        let trialEnd = Self.t0.addingTimeInterval(1_800)
        transport.answers["validate"] = .body(trialBody(expiresAt: "2027-01-15T08:30:00Z"))
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(trialContents(expiresAt: "2027-01-15T08:30:00Z"), algorithm: .plain)))
        try storeLicense(heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: trialEnd)
        guard case .trial = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        clock.advance(to: trialEnd)
        await waitForSleep(until: trialEnd.addingTimeInterval(3_600))

        guard case .trialEnded(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(license.expired)
        #expect(transport.paths == ["validate", "check-out"])

        transport.answers["validate"] = .body(trialEndedBody)
        try await manager.refresh()
        #expect(transport.paths.last == "validate")
        guard case .trialEnded = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    static let expiry = "2027-01-15T08:30:00Z"
    static let expiryDate = t0.addingTimeInterval(1_800)
    static let expiringBody = matchingValidBody.replacingOccurrences(
        of: #""expires_at":"2027-06-01T00:00:00Z""#,
        with: #""expires_at":"\#(expiry)""#
    )
    static let expiredBody = trialEndedBody.replacingOccurrences(of: #","trial":true"#, with: "")

    func expiringContents(strategy: String = "expire", gracePeriodSeconds: Int? = nil) -> LicenseFileFactory.Contents {
        var contents = LicenseFileFactory.Contents()
        contents.licenseExpiresAt = Self.expiry
        contents.strategy = strategy
        contents.gracePeriodSeconds = gracePeriodSeconds
        return contents
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRunningLicenseIsValidatedAgainAtItsExpiry() async throws {
        transport.answers["validate"] = .body(Self.expiringBody)
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(expiringContents(), algorithm: .plain)))
        try storeLicense(heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.expiryDate)
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        transport.answers["validate"] = .body(Self.expiredBody)
        clock.advance(to: Self.expiryDate)
        await waitUntil { manager.state.refusalReason == .expired }

        #expect(transport.paths == ["validate", "check-out", "validate"])
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRunningLicenseWithoutANetworkEndsAtTheEndOfItsGracePeriod() async throws {
        let graceEnd = Self.expiryDate.addingTimeInterval(1_800)
        transport.answers["validate"] = .body(Self.expiringBody)
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(expiringContents(gracePeriodSeconds: 1_800), algorithm: .plain)))
        try storeLicense(heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.expiryDate)

        transport.goOffline()
        clock.advance(to: Self.expiryDate)
        await waitForSleep(until: graceEnd)
        guard case .licensed(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(license.status == .grace)

        clock.advance(to: graceEnd)
        await waitUntil { manager.state.refusalReason == .expired }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aLicenseThatKeepsAccessIsValidatedOnceAtItsExpiry() async throws {
        transport.answers["validate"] = .body(Self.expiringBody)
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(expiringContents(strategy: "keep_access"), algorithm: .plain)))
        try storeLicense(heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.expiryDate)

        transport.answers["validate"] = .body(Self.expiringBody.replacingOccurrences(
            of: #""status":"active","expired":false"#,
            with: #""status":"expired","expired":true"#
        ))
        clock.advance(to: Self.expiryDate)
        await waitForSleep(until: Self.expiryDate.addingTimeInterval(3_600))

        guard case .licensed(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(license.expired)
        #expect(license.status == .expired)
        #expect(transport.paths == ["validate", "check-out", "validate"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aGracePeriodOfUnknownLengthIsValidatedAgainAfterTheRetryInterval() async throws {
        transport.answers["validate"] = .body(untrackedValidBody
            .replacingOccurrences(of: #""expires_at":"2026-12-20T00:00:00Z""#, with: #""expires_at":"2027-01-15T07:00:00Z""#)
            .replacingOccurrences(of: #""status":"active""#, with: #""status":"grace""#))
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager(algorithm: nil, retryInterval: 600)
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(600))
        guard case .licensed(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(license.status == .grace)

        transport.answers["validate"] = .body(Self.expiredBody)
        clock.advance(to: Self.t0.addingTimeInterval(600))
        await waitUntil { manager.state.refusalReason == .expired }
        #expect(transport.paths == ["validate", "validate"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aFailedHeartbeatIsSentAgainAfterAQuarterOfTheInterval() async throws {
        transport.answers["heartbeat"] = .offline
        transport.answers["validate"] = .offline
        try storeLicense(processHeartbeatInterval: nil)
        let manager = try manager()

        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(900))

        transport.answers["heartbeat"] = .body(Self.validWithoutProcessesBody)
        clock.advance(to: Self.t0.addingTimeInterval(900))
        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(transport.paths == ["heartbeat", "validate", "heartbeat"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshWithoutANetworkSendsNoHeartbeatAndNoSpawn() async throws {
        try storeLicense()
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        transport.goOffline()

        await #expect(throws: SeatifyError.network(URLError(.notConnectedToInternet))) {
            try await manager.refresh()
        }

        #expect(transport.paths == ["heartbeat", "processes/spawn", "validate", "check-out", "validate"])
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    // MARK: failed check-outs

    @available(macOS 14, iOS 17, *)
    @Test func anActivationWhoseCheckOutFailsChecksOutAgainAfterTheRetryInterval() async throws {
        transport.answers["claim"] = .body(untrackedValidBody)
        transport.answers["validate"] = .body(untrackedValidBody)
        transport.answers["check-out"] = .offline
        let manager = try manager(retryInterval: 600)

        try await manager.activate(licenseKey: LicenseFileFactory.licenseKey)
        await waitForSleep(until: Self.t0.addingTimeInterval(600))

        transport.answers["check-out"] = .body(checkOutBody(files.certificate(algorithm: .plain)))
        clock.advance(to: Self.t0.addingTimeInterval(600))
        await waitUntil { transport.paths.count == 4 }
        #expect(transport.paths == ["claim", "check-out", "validate", "check-out"])
        await waitUntil { (try? store.load()?.licenseFile) != nil }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aTrialStartWhoseCheckOutFailsChecksOutAgainAfterTheRetryInterval() async throws {
        transport.answers["start-trial"] = .body(trialStartBody(trialBody()))
        transport.answers["validate"] = .body(trialBody())
        transport.answers["check-out"] = .offline
        let manager = try manager(retryInterval: 600)

        try await manager.startTrial()
        await waitForSleep(until: Self.t0.addingTimeInterval(600))

        transport.answers["check-out"] = .body(checkOutBody(files.certificate(trialContents(), algorithm: .plain)))
        clock.advance(to: Self.t0.addingTimeInterval(600))
        await waitUntil { transport.paths.count == 4 }
        #expect(transport.paths == ["start-trial", "check-out", "validate", "check-out"])
        await waitUntil { (try? store.load()?.licenseFile) != nil }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationWithoutAFileWhoseCheckOutFailsChecksOutAgainAfterTheRetryInterval() async throws {
        transport.answers["validate"] = .body(untrackedValidBody)
        transport.answers["check-out"] = .offline
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager(retryInterval: 600)

        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(600))

        transport.answers["check-out"] = .body(checkOutBody(files.certificate(algorithm: .plain)))
        clock.advance(to: Self.t0.addingTimeInterval(600))
        await waitUntil { transport.paths.count == 4 }
        #expect(transport.paths == ["validate", "check-out", "validate", "check-out"])
        await waitUntil { (try? store.load()?.licenseFile) != nil }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aPolicyWithoutLicenseFilesIsNotCheckedOutAgainAfterTheRetryInterval() async throws {
        transport.answers["validate"] = .body(untrackedValidBody)
        transport.answers["check-out"] = .body(checkOutRefusedBody)
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager(retryInterval: 600)

        await manager.start()

        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))
        #expect(transport.paths == ["validate", "check-out"])
    }

    // MARK: the pending trial start

    static let trialUser = LicenseUser(externalRef: "user-42", email: "anna@example.com")

    func answerTrialStart() {
        transport.answers["start-trial"] = .body(trialStartBody(trialBody()))
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(trialContents(), algorithm: .plain)))
    }

    @available(macOS 14, iOS 17, *)
    func startTrialOffline(_ manager: LicenseManager) async {
        transport.answers["start-trial"] = .offline
        await manager.start()
        await #expect(throws: SeatifyError.network(URLError(.notConnectedToInternet))) {
            try await manager.startTrial(user: Self.trialUser)
        }
        #expect(manager.isTrialStartPending)
        #expect(manager.state == .unlicensed)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aTrialStartThatFailsOnTheNetworkIsSentAgainWhenTheNetworkComesBack() async throws {
        let manager = try manager()
        await startTrialOffline(manager)

        answerTrialStart()
        network.reportAvailable()

        await waitUntil { !manager.isTrialStartPending }
        guard case .trial = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(transport.paths == ["start-trial", "start-trial", "check-out"])
        #expect(try store.load()?.user == Self.trialUser)
        #expect(manager.storedUser == Self.trialUser)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aPendingTrialStartIsSentAgainWhenTheApplicationBecomesActive() async throws {
        let manager = try manager()
        await startTrialOffline(manager)

        answerTrialStart()
        manager.applicationBecameActive()

        await waitUntil { !manager.isTrialStartPending }
        #expect(transport.paths == ["start-trial", "start-trial", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aPendingTrialStartIsSentAgainAfterTheRetryInterval() async throws {
        let manager = try manager(retryInterval: 600)
        await startTrialOffline(manager)
        await waitForSleep(until: Self.t0.addingTimeInterval(600))
        #expect(transport.paths == ["start-trial"])

        clock.advance(to: Self.t0.addingTimeInterval(600))
        await waitForSleep(until: Self.t0.addingTimeInterval(1_200))
        #expect(transport.paths == ["start-trial", "start-trial"])
        #expect(manager.isTrialStartPending)

        answerTrialStart()
        clock.advance(to: Self.t0.addingTimeInterval(1_200))
        await waitUntil { !manager.isTrialStartPending }
        guard case .trial = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefusedRetryEndsThePendingTrialStart() async throws {
        let manager = try manager()
        await startTrialOffline(manager)

        transport.answers["start-trial"] = .body(trialRefusedBody("trial_limit_reached"))
        network.reportAvailable()

        await waitUntil { !manager.isTrialStartPending }
        #expect(manager.state == .unlicensed)
        #expect(try store.load() == nil)
        #expect(transport.paths == ["start-trial", "start-trial"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRateLimitedTrialStartWaitsForRetryAfter() async throws {
        let manager = try manager()
        transport.answers["start-trial"] = .status(429, headers: ["Retry-After": "7200"])
        await manager.start()
        await #expect(throws: SeatifyError.rateLimited(retryAfter: 7_200)) {
            try await manager.startTrial()
        }
        #expect(manager.isTrialStartPending)

        network.reportAvailable()
        manager.applicationBecameActive()

        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))
        clock.advance(to: Self.t0.addingTimeInterval(3_600))
        await waitForSleep(until: Self.t0.addingTimeInterval(7_200))
        #expect(transport.paths == ["start-trial"])
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: ["forget", "stop", "activate"])
    func aCallEndsThePendingTrialStart(call: String) async throws {
        let manager = try manager()
        await startTrialOffline(manager)

        switch call {
        case "forget":
            try await manager.forget()
        case "stop":
            await manager.stop()
        default:
            transport.answers["claim"] = .offline
            try? await manager.activate(licenseKey: LicenseFileFactory.licenseKey)
        }

        #expect(!manager.isTrialStartPending)
        answerTrialStart()
        network.reportAvailable()
        manager.applicationBecameActive()
        clock.advance(to: Self.t0.addingTimeInterval(3_600))
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(transport.paths.filter { $0 == "start-trial" }.count == 1)
        #expect(manager.state == .unlicensed)
    }

    // MARK: Retry-After

    @available(macOS 14, iOS 17, *)
    @Test func aRateLimitedValidationIsSentAgainAfterRetryAfter() async throws {
        transport.answers["validate"] = .status(429, headers: ["Retry-After": "7200"])
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        let manager = try manager(algorithm: nil)

        await manager.start()
        #expect(manager.state == .unverified(.rateLimited(retryAfter: 7_200)))
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))

        clock.advance(to: Self.t0.addingTimeInterval(3_600))
        await waitForSleep(until: Self.t0.addingTimeInterval(7_200))
        #expect(transport.paths == ["validate"])

        transport.answers["validate"] = .body(untrackedValidBody)
        clock.advance(to: Self.t0.addingTimeInterval(7_200))
        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(transport.paths == ["validate", "validate"])
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: ["4294967295", "inf"])
    func aLongRetryAfterDoesNotKeepTheAccessAfterTheEndOfTheFile(retryAfter: String) async throws {
        var contents = LicenseFileFactory.Contents()
        contents.expiry = "2027-01-15T18:00:00Z"
        try storeFile(contents)
        transport.answers["validate"] = .status(429, headers: ["Retry-After": retryAfter])
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        clock.advance(to: Self.t0.addingTimeInterval(Self.day - 60))
        await waitForSleep(until: Self.t0.addingTimeInterval(Self.day))
        #expect(transport.paths == ["validate"])
        clock.advance(to: Self.t0.addingTimeInterval(Self.day))
        await waitUntil { if case .unverified = manager.state { true } else { false } }

        #expect(manager.state == .unverified(.licenseFileExpired(expiresAt: Self.t0.addingTimeInterval(36_000))))
        #expect(transport.paths == ["validate", "validate"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aLongRetryAfterDelaysATrialStartForAtMostOneDay() async throws {
        let manager = try manager()
        transport.answers["start-trial"] = .status(429, headers: ["Retry-After": "4294967295"])
        await manager.start()
        await #expect(throws: SeatifyError.rateLimited(retryAfter: 4_294_967_295)) {
            try await manager.startTrial()
        }

        clock.advance(to: Self.t0.addingTimeInterval(Self.day - 60))
        await waitForSleep(until: Self.t0.addingTimeInterval(Self.day))
        #expect(transport.paths == ["start-trial"])
        answerTrialStart()
        clock.advance(to: Self.t0.addingTimeInterval(Self.day))

        await waitUntil { !manager.isTrialStartPending }
        #expect(transport.paths == ["start-trial", "start-trial", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRateLimitedHeartbeatIsSentAgainAfterRetryAfter() async throws {
        transport.answers["heartbeat"] = .status(429, headers: ["Retry-After": "7200"])
        transport.answers["validate"] = .offline
        try storeLicense(processHeartbeatInterval: nil)
        let manager = try manager()

        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))
        #expect(transport.paths == ["heartbeat", "validate"])

        clock.advance(to: Self.t0.addingTimeInterval(3_600))
        await waitForSleep(until: Self.t0.addingTimeInterval(7_200))
        #expect(transport.paths == ["heartbeat", "validate", "validate"])

        transport.answers["heartbeat"] = .body(Self.validWithoutProcessesBody)
        transport.answers["validate"] = .body(Self.validWithoutProcessesBody)
        clock.advance(to: Self.t0.addingTimeInterval(7_200))
        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(transport.paths.last == "heartbeat")
    }

    @available(macOS 14, iOS 17, *)
    @Test func aHeartbeatThatWaitsPastTheEndOfItsLeaseEndsTheLease() async throws {
        for path in ["claim", "validate", "heartbeat"] {
            transport.answers[path] = .body(Self.validWithoutProcessesBody)
        }
        try storeLicense(processHeartbeatInterval: nil)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_540))
        transport.answers["heartbeat"] = .status(429, headers: ["Retry-After": "7200"])

        clock.advance(to: Self.t0.addingTimeInterval(3_540))
        await waitForSleep(until: Self.t0.addingTimeInterval(5_400))
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        clock.advance(to: Self.t0.addingTimeInterval(5_400))
        await waitUntil { manager.state == .unverified(.rateLimited(retryAfter: 7_200)) }
        #expect(transport.paths.filter { $0 == "heartbeat" }.count == 2)
    }

    @available(macOS 14, iOS 17, *)
    @Test func theLeaseOfASlowClaimIsMeasuredFromTheTimeOfSending() async throws {
        transport.answers["claim"] = .body(Self.validWithoutProcessesBody)
        transport.answers["heartbeat"] = .status(429, headers: ["Retry-After": "7200"])
        transport.delays["claim"] = 0.1
        let manager = try manager(algorithm: nil)

        let activation = Task { try await manager.activate(licenseKey: LicenseFileFactory.licenseKey) }
        await waitUntil { transport.paths == ["claim"] }
        clock.advance(to: Self.t0.addingTimeInterval(600))
        try await activation.value
        await waitForSleep(until: Self.t0.addingTimeInterval(4_140))
        clock.advance(to: Self.t0.addingTimeInterval(4_140))

        await waitForSleep(until: Self.t0.addingTimeInterval(5_400))
    }

    // MARK: the network comes back

    @available(macOS 14, iOS 17, *)
    @Test func theNetworkIsWatchedFromStartUntilStop() async throws {
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        transport.answers["validate"] = .body(untrackedValidBody)
        let manager = try manager(algorithm: nil)
        #expect(!network.isRunning)

        await manager.start()
        #expect(network.isRunning)

        await manager.stop()
        #expect(!network.isRunning)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationThatFailedOnTheNetworkRunsWhenTheNetworkComesBack() async throws {
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        transport.answers["validate"] = .offline
        let manager = try manager(algorithm: nil)
        await manager.start()
        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))

        transport.answers["validate"] = .body(untrackedValidBody)
        network.reportAvailable()

        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(transport.paths == ["validate", "validate"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aHeartbeatThatFailedOnTheNetworkIsSentWhenTheNetworkComesBack() async throws {
        try storeLicense(processHeartbeatInterval: nil)
        transport.answers["heartbeat"] = .offline
        transport.answers["validate"] = .offline
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(900))
        #expect(transport.paths == ["heartbeat", "validate"])
        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))

        transport.answers["heartbeat"] = .body(Self.validWithoutProcessesBody)
        transport.answers["validate"] = .body(Self.validWithoutProcessesBody)
        network.reportAvailable()

        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(Set(transport.paths.dropFirst(2)) == ["heartbeat", "validate", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRateLimitedValidationKeepsItsTimeWhenTheNetworkComesBack() async throws {
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        transport.answers["validate"] = .status(429, headers: ["Retry-After": "7200"])
        let manager = try manager(algorithm: nil)
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))

        network.reportAvailable()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(transport.paths == ["validate"])
        #expect(clock.sleepDeadlines == [Self.t0.addingTimeInterval(3_600)])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aHeartbeatThatWasSentAgainIsNotSentEarlyWhenTheNetworkComesBack() async throws {
        try storeLicense(processHeartbeatInterval: nil)
        transport.answers["heartbeat"] = .offline
        transport.answers["validate"] = .body(Self.validWithoutProcessesBody)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(900))

        transport.answers["heartbeat"] = .body(Self.validWithoutProcessesBody)
        clock.advance(to: Self.t0.addingTimeInterval(900))
        await waitForSleep(until: Self.t0.addingTimeInterval(900 + 3_540))
        let sent = transport.paths

        network.reportAvailable()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(transport.paths == sent)
        #expect(sent.last == "heartbeat")
    }

    // MARK: the stored license file

    static let matchingValidBody = untrackedValidBody
        .replacingOccurrences(
            of: #""name":"CIRRUS Team Floating Devices #0007","expires_at":"2026-12-20T00:00:00Z""#,
            with: #""name":"ATLAS Perpetual Desktop #0016","expires_at":"2027-06-01T00:00:00Z""#
        )
        .replacingOccurrences(of: #"{"code":"EXPORT_4K","name":"4K Export"}"#, with: #"{"code":"AUDIT_LOG","name":"Audit Log"}"#)
        .replacingOccurrences(
            of: #""limits":{"max_devices":50,"max_seats":null,"max_processes":4}"#,
            with: #""limits":{"max_devices":6,"max_seats":null,"max_processes":1}"#
        )

    static let heartbeatContents = LicenseFileFactory.Contents(
        heartbeat: #"{"required":true,"interval_seconds":3600,"grace_seconds":1800}"#
    )
    static let processesContents = LicenseFileFactory.Contents(
        processHeartbeat: #"{"tracked":true,"interval_seconds":300,"grace_seconds":120}"#
    )
    static let noProcessesContents = LicenseFileFactory.Contents(
        processHeartbeat: #"{"tracked":false,"interval_seconds":null,"grace_seconds":null}"#
    )
    static let matchingProcessesBody = matchingValidBody.replacingOccurrences(
        of: untrackedProcess,
        with: #""process_heartbeat":{"tracked":true,"interval_seconds":300,"grace_seconds":120}"#
    )

    @discardableResult
    func storeFile(_ contents: LicenseFileFactory.Contents) throws -> String {
        let certificate = files.certificate(contents, algorithm: .plain)
        try store.save(StoredLicense(
            licenseKey: LicenseFileFactory.licenseKey,
            user: nil,
            latestSeenAt: Self.t0,
            licenseFile: certificate
        ))
        return certificate
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationThatMatchesARecentFileKeepsTheFile() async throws {
        let file = try storeFile(LicenseFileFactory.Contents())
        transport.answers["validate"] = .body(Self.matchingValidBody)
        let manager = try manager()

        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))

        #expect(transport.paths == ["validate"])
        #expect(try store.load()?.licenseFile == file)
        guard case .licensed(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(license.verifiedAt == Self.t0)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationChecksOutANewFileWhenTheFileIsOlderThanTheRefreshInterval() async throws {
        try storeFile(LicenseFileFactory.Contents())
        transport.answers["validate"] = .body(Self.matchingValidBody)
        clock.now = Self.t0.addingTimeInterval(7 * Self.day)
        let manager = try manager()

        await manager.start()
        await waitUntil { transport.paths.count == 2 }

        #expect(transport.paths == ["validate", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationChecksOutANewFileWhenAQuarterOfItsLifetimeIsLeft() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.issued = "2027-01-10T08:00:00Z"
        contents.expiry = "2027-01-18T08:00:00Z"
        try storeFile(contents)
        transport.answers["validate"] = .body(Self.matchingValidBody)
        clock.now = Self.t0.addingTimeInterval(Self.day - 1)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(Self.day))
        #expect(transport.paths == ["validate"])

        clock.advance(to: Self.t0.addingTimeInterval(Self.day))
        await waitUntil { transport.paths.count == 3 }

        #expect(transport.paths == ["validate", "validate", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [
        (#""name":"ATLAS Perpetual Desktop #0016""#, #""name":"ATLAS Perpetual Desktop #0017""#),
        (#""expires_at":"2027-06-01T00:00:00Z""#, #""expires_at":"2027-07-01T00:00:00Z""#),
        (#""activated_at":"2026-01-22T01:50:56Z"}"#, #""activated_at":"2026-01-22T01:50:56Z","trial":true}"#),
        (#"{"code":"AUDIT_LOG","name":"Audit Log"}"#, #"{"code":"EXPORT_4K","name":"4K Export"}"#),
        (#""max_devices":6"#, #""max_devices":7"#),
    ])
    func aValidationChecksOutANewFileWhenTheLicenseChanged(_ change: (String, String)) async throws {
        try storeFile(LicenseFileFactory.Contents())
        let body = Self.matchingValidBody.replacingOccurrences(of: change.0, with: change.1)
        #expect(body != Self.matchingValidBody)
        transport.answers["validate"] = .body(body)
        let manager = try manager()

        await manager.start()
        await waitUntil { transport.paths.count == 2 }

        #expect(transport.paths == ["validate", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func theEntitlementsAreComparedInAnyOrder() async throws {
        try storeFile(LicenseFileFactory.Contents())
        let body = Self.matchingValidBody.replacingOccurrences(
            of: #"[{"code":"API_ACCESS","name":"API Access"},{"code":"AUDIT_LOG","name":"Audit Log"}]"#,
            with: #"[{"code":"AUDIT_LOG","name":"Audit Log"},{"code":"API_ACCESS","name":"API Access"}]"#
        )
        #expect(body != Self.matchingValidBody)
        transport.answers["validate"] = .body(body)
        let manager = try manager()

        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))

        #expect(transport.paths == ["validate"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func theRefreshIsDueWhenAQuarterOfTheLifetimeOfTheFileIsLeft() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.expiry = "2027-01-16T08:00:00Z"
        try storeFile(contents)
        transport.answers["validate"] = .body(Self.matchingValidBody)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))
        #expect(transport.paths == ["validate"])

        let renewalTime = Self.t0.addingTimeInterval(18 * 3_600)
        clock.advance(to: renewalTime.addingTimeInterval(-60))
        await waitForSleep(until: renewalTime)
        #expect(transport.paths == ["validate"])

        clock.advance(to: renewalTime)
        await waitUntil { transport.paths.count == 3 }
        #expect(transport.paths == ["validate", "validate", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aFailedCheckOutOfAFileThatNeedsRenewalIsTriedAgainAfterTheRetryInterval() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.expiry = "2027-01-16T08:00:00Z"
        try storeFile(contents)
        transport.answers["validate"] = .body(Self.matchingValidBody)
        transport.answers["check-out"] = .offline
        let renewalTime = Self.t0.addingTimeInterval(18 * 3_600)
        clock.now = renewalTime
        let manager = try manager(retryInterval: 600)

        await manager.start()
        await waitForSleep(until: renewalTime.addingTimeInterval(600))

        #expect(transport.paths == ["validate", "check-out"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshWithoutANetworkIsTriedAgainWhenTheFileExpires() async throws {
        var contents = LicenseFileFactory.Contents()
        contents.issued = "2027-01-14T08:00:00Z"
        contents.expiry = "2027-01-15T08:30:00Z"
        try storeFile(contents)
        transport.goOffline()
        let manager = try manager()
        await manager.start()
        let retryTime = Self.t0.addingTimeInterval(1_801)
        await waitForSleep(until: retryTime)
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        clock.advance(to: retryTime)
        await waitUntil { if case .unverified = manager.state { true } else { false } }

        #expect(manager.state == .unverified(.licenseFileExpired(expiresAt: Self.t0.addingTimeInterval(1_800))))
    }

    // MARK: leases

    @available(macOS 14, iOS 17, *)
    @Test func aLapsedLeaseIsClaimedAgainAndTheProcessIsSpawnedAgain() async throws {
        try storeLicense()
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        transport.answers["heartbeat"] = .body(trackedRefusalBody("not_claimed"))

        clock.advance(to: Self.t0.addingTimeInterval(3_540))
        await waitForSleep(until: Self.t0.addingTimeInterval(3_810))

        #expect(transport.paths == ["heartbeat", "processes/spawn", "validate", "check-out", "heartbeat", "claim", "processes/spawn"])
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: ["offline", "rateLimited"])
    func aFailedClaimAfterALapsedLeaseIsTriedAgain(failure: String) async throws {
        try storeLicense()
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        for path in ["heartbeat", "processes/heartbeat", "processes/spawn"] {
            transport.answers[path] = .body(trackedRefusalBody("not_claimed"))
        }
        transport.answers["claim"] = failure == "offline" ? .offline : .status(429, headers: ["Retry-After": "900"])

        clock.advance(to: Self.t0.addingTimeInterval(270))
        await waitForSleep(until: Self.t0.addingTimeInterval(420))
        #expect(transport.paths.dropFirst(4) == ["processes/heartbeat", "claim"])

        clock.advance(to: Self.t0.addingTimeInterval(420))
        await waitForSleep(until: Self.t0.addingTimeInterval(1_170))
        #expect(transport.paths.count == 6)
        #expect(manager.state == .unverified(failure == "offline" ? .network(URLError(.notConnectedToInternet)) : .rateLimited(retryAfter: 900)))
        #expect(try store.load()?.licenseFile != nil)

        transport.answers["claim"] = .body(validBody)
        transport.answers["processes/spawn"] = .body(spawnedBody)
        clock.advance(to: Self.t0.addingTimeInterval(1_170))
        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(transport.paths.dropFirst(6) == ["heartbeat", "claim", "processes/spawn"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aFailedClaimAfterAHeartbeatSendsNoProcessRequestBeforeTheNextTry() async throws {
        try storeLicense()
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        for path in ["heartbeat", "processes/heartbeat", "processes/spawn"] {
            transport.answers[path] = .body(trackedRefusalBody("not_claimed"))
        }
        transport.answers["claim"] = .status(429, headers: ["Retry-After": "900"])

        clock.advance(to: Self.t0.addingTimeInterval(3_540))
        await waitForSleep(until: Self.t0.addingTimeInterval(4_440))
        #expect(transport.paths.dropFirst(4) == ["heartbeat", "claim"])

        clock.advance(to: Self.t0.addingTimeInterval(4_440))
        await waitForSleep(until: Self.t0.addingTimeInterval(5_340))
        #expect(transport.paths.dropFirst(6) == ["heartbeat", "claim"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aFailedClaimAfterASpawnIsNotARefusal() async throws {
        try storeLicense()
        transport.answers["processes/spawn"] = .body(trackedRefusalBody("not_claimed"))
        transport.answers["claim"] = .status(429, headers: ["Retry-After": "900"])
        let manager = try manager()

        await manager.start()

        #expect(transport.paths == ["heartbeat", "processes/spawn", "claim"])
        #expect(manager.state == .unverified(.rateLimited(retryAfter: 900)))
        #expect(try store.load()?.licenseFile != nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func theProcessIsSpawnedWhenTheNetworkComesBackAfterAFailedClaim() async throws {
        try storeLicense()
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        transport.answers["processes/heartbeat"] = .body(trackedRefusalBody("not_claimed"))
        transport.answers["claim"] = .offline
        clock.advance(to: Self.t0.addingTimeInterval(270))
        await waitForSleep(until: Self.t0.addingTimeInterval(420))

        network.reportAvailable()

        await waitForSleep(until: Self.t0.addingTimeInterval(540))
        #expect(transport.paths.dropFirst(4) == ["processes/heartbeat", "claim", "heartbeat", "processes/spawn"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationAfterALapsedLeaseClaimsAgain() async throws {
        try storeLicense(withFile: false)
        transport.answers["validate"] = .body(trackedRefusalBody("not_claimed"))
        let manager = try manager()

        await manager.start()

        #expect(transport.paths == ["validate", "claim", "check-out", "processes/spawn"])
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test func notClaimedWithoutHeartbeatsIsNotClaimedAgain() async throws {
        try storeLicense(withFile: false, heartbeatInterval: nil, processHeartbeatInterval: nil)
        transport.answers["validate"] = .body(refusedBody("not_claimed"))
        let manager = try manager()

        await manager.start()

        #expect(transport.paths == ["validate"])
        #expect(manager.state.refusalReason == .notClaimed)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefusedHeartbeatIsARefusal() async throws {
        try storeLicense()
        transport.answers["heartbeat"] = .body(suspendedBody)
        let manager = try manager()

        await manager.start()

        #expect(manager.state.refusalReason == .suspended)
        #expect(transport.paths == ["heartbeat"])
        #expect(try store.load()?.licenseFile == nil)
    }

    @available(macOS 14, iOS 17, *)
    @Test func heartbeatNotRequiredStopsTheHeartbeats() async throws {
        try storeLicense()
        transport.answers["heartbeat"] = .body(refusedBody("heartbeat_not_required"))
        let manager = try manager()

        await manager.start()

        #expect(transport.paths == ["heartbeat"])
        #expect(try store.load()?.heartbeatInterval == nil)
        #expect(try store.load()?.processHeartbeatInterval == nil)
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    // MARK: processes

    @available(macOS 14, iOS 17, *)
    @Test func aProcessLimitIsARefusalThatKeepsTheFile() async throws {
        try storeLicense()
        transport.answers["processes/spawn"] = .body(processLimitReachedBody)
        let manager = try manager(retryInterval: 600)

        await manager.start()

        #expect(manager.state.refusalReason == .processLimitReached)
        #expect(try store.load()?.licenseFile != nil)
        await waitForSleep(until: Self.t0.addingTimeInterval(600))

        transport.answers["processes/spawn"] = .body(spawnedBody)
        clock.advance(to: Self.t0.addingTimeInterval(600))
        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(transport.paths == ["heartbeat", "processes/spawn", "validate", "check-out", "processes/spawn"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aProcessLimitIsTriedAgainWhenTheApplicationBecomesActive() async throws {
        try storeLicense()
        transport.answers["processes/spawn"] = .body(processLimitReachedBody)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_540))
        transport.answers["processes/spawn"] = .body(spawnedBody)

        manager.applicationBecameActive()

        await waitUntil { if case .licensed = manager.state { true } else { false } }
        #expect(transport.paths == ["heartbeat", "processes/spawn", "validate", "check-out", "processes/spawn"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aRefreshSpawnsAgainAfterTheProcessLimit() async throws {
        try storeLicense()
        transport.answers["processes/spawn"] = .body(processLimitReachedBody)
        let manager = try manager()
        await manager.start()
        transport.answers["processes/spawn"] = .body(spawnedBody)

        try await manager.refresh()

        #expect(transport.paths == ["heartbeat", "processes/spawn", "validate", "check-out", "processes/spawn"])
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aProcessThatWasNotSpawnedIsSpawnedAgain() async throws {
        try storeLicense(heartbeatInterval: nil)
        transport.answers["processes/spawn"] = .body(Self.spawnedWithoutHeartbeatsBody)
        transport.answers["validate"] = .body(Self.validWithoutHeartbeatsBody)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        transport.answers["processes/heartbeat"] = .body(
            processLimitReachedBody
                .replacingOccurrences(of: "process_limit_reached", with: "process_not_spawned")
                .replacingOccurrences(of: Self.requiredHeartbeat, with: Self.noHeartbeat)
        )

        clock.advance(to: Self.t0.addingTimeInterval(270))
        await waitForSleep(until: Self.t0.addingTimeInterval(540))

        #expect(transport.paths == ["processes/spawn", "validate", "check-out", "processes/heartbeat", "processes/spawn"])
    }

    // MARK: the lease rule

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [(3_600, nil), (nil, 300), (3_600, 300)] as [(Int?, Int?)])
    func aStartWithoutANetworkUnderALeaseIsUnverifiedWithAValidFile(heartbeatInterval: Int?, processHeartbeatInterval: Int?) async throws {
        try storeLicense(heartbeatInterval: heartbeatInterval, processHeartbeatInterval: processHeartbeatInterval)
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        await waitUntil { transport.paths.contains("validate") }
        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aStartWithoutANetworkAndWithoutALeaseIsLicensedFromTheFile() async throws {
        try storeLicense(heartbeatInterval: nil, processHeartbeatInterval: nil)
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aLicenseFileWithHeartbeatsWithoutANetworkIsUnverified() async throws {
        try storeFile(Self.heartbeatContents)
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        await waitUntil { transport.paths.contains("validate") }
        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aLicenseFileWithHeartbeatsIsLicensedAfterAHeartbeatAndReleasedAtTheStop() async throws {
        try storeFile(Self.heartbeatContents)
        transport.answers["heartbeat"] = .body(Self.validWithoutProcessesBody)
        let manager = try manager()

        await manager.start()

        #expect(transport.paths == ["heartbeat"])
        #expect(try store.load()?.heartbeatInterval == 3_600)
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        await manager.stop()
        #expect(transport.paths.last == "release")
    }

    @available(macOS 14, iOS 17, *)
    @Test func theFileFollowsAPolicyThatStartsRequiringHeartbeats() async throws {
        let matchingHeartbeatBody = Self.matchingValidBody.replacingOccurrences(of: Self.noHeartbeat, with: Self.requiredHeartbeat)
        try storeFile(LicenseFileFactory.Contents())
        transport.answers["validate"] = .body(matchingHeartbeatBody)
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(Self.heartbeatContents, algorithm: .plain)))
        transport.answers["heartbeat"] = .body(matchingHeartbeatBody)
        let first = try manager()
        await first.start()
        await waitUntil { transport.paths == ["validate", "check-out", "heartbeat"] }
        await first.stop()

        transport.goOffline()
        let second = try manager()
        await second.start()

        #expect(second.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func theFileFollowsAPolicyThatStopsRequiringHeartbeats() async throws {
        let matchingHeartbeatBody = Self.matchingValidBody.replacingOccurrences(of: Self.noHeartbeat, with: Self.requiredHeartbeat)
        try storeFile(Self.heartbeatContents)
        transport.answers["validate"] = .body(matchingHeartbeatBody)
        transport.answers["heartbeat"] = .body(matchingHeartbeatBody)
        let first = try manager()
        await first.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_540))
        #expect(transport.paths == ["heartbeat", "validate"])

        transport.answers["validate"] = .body(Self.matchingValidBody)
        transport.answers["heartbeat"] = .body(refusedBody("heartbeat_not_required"))
        clock.advance(to: Self.t0.addingTimeInterval(3_540))
        await waitForSleep(until: Self.t0.addingTimeInterval(3_541))
        clock.advance(to: Self.t0.addingTimeInterval(3_541))
        await waitUntil { transport.paths.count == 5 }
        #expect(transport.paths == ["heartbeat", "validate", "heartbeat", "validate", "check-out"])
        await first.stop()

        transport.goOffline()
        let second = try manager()
        await second.start()

        guard case .licensed = second.state else {
            Issue.record("The state is \(second.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [nil, 86_400])
    func aLicenseFileWithProcessesWithoutANetworkIsUnverified(storedInterval: Int?) async throws {
        try store.save(StoredLicense(
            licenseKey: LicenseFileFactory.licenseKey,
            user: nil,
            latestSeenAt: Self.t0,
            licenseFile: files.certificate(Self.processesContents, algorithm: .plain),
            processHeartbeatInterval: storedInterval
        ))
        transport.goOffline()
        let manager = try manager()

        await manager.start()

        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
        #expect(try store.load()?.processHeartbeatInterval == 300)
        await waitUntil { transport.paths.contains("validate") }
        #expect(manager.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aLicenseFileWithProcessesIsLicensedAfterASpawnAndExitsAtTheStop() async throws {
        try storeFile(Self.processesContents)
        transport.answers["processes/spawn"] = .body(Self.spawnedWithoutHeartbeatsBody)
        let manager = try manager()

        await manager.start()

        #expect(transport.paths == ["processes/spawn"])
        #expect(try store.load()?.processHeartbeatInterval == 300)
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        await manager.stop()
        #expect(transport.paths.last == "processes/exit")
    }

    // A license keeps its own process limit after its policy stops tracking processes. A spawn is then
    // refused, so the limit must not make the manager wait for a lease.
    @available(macOS 14, iOS 17, *)
    @Test func aLicenseFileWithOnlyAProcessLimitGrantsAccessWithoutANetwork() async throws {
        try storeFile(Self.noProcessesContents)
        transport.goOffline()
        let manager = try manager()

        await manager.start()
        await waitUntil { transport.paths == ["validate"] }

        guard case .licensed(let license) = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }
        #expect(license.limits.maxProcesses == 1)
    }

    @available(macOS 14, iOS 17, *)
    @Test(arguments: [true, false])
    func theFileFollowsAPolicyThatStartsTrackingProcesses(fromAnOlderFile: Bool) async throws {
        try storeFile(fromAnOlderFile ? LicenseFileFactory.Contents() : Self.noProcessesContents)
        transport.answers["validate"] = .body(Self.matchingProcessesBody)
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(Self.processesContents, algorithm: .plain)))
        transport.answers["processes/spawn"] = .body(Self.spawnedWithoutHeartbeatsBody)
        let first = try manager()
        await first.start()
        await waitUntil { transport.paths == ["validate", "check-out", "processes/spawn"] }
        await first.stop()

        transport.goOffline()
        let second = try manager()
        await second.start()

        #expect(second.state == .unverified(.network(URLError(.notConnectedToInternet))))
    }

    @available(macOS 14, iOS 17, *)
    @Test func theFileFollowsAPolicyThatStopsTrackingProcesses() async throws {
        try storeFile(Self.processesContents)
        transport.answers["validate"] = .body(Self.matchingProcessesBody)
        transport.answers["processes/spawn"] = .body(Self.spawnedWithoutHeartbeatsBody)
        let first = try manager()
        await first.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))
        #expect(transport.paths == ["processes/spawn", "validate"])

        transport.answers["validate"] = .body(Self.matchingValidBody)
        transport.answers["check-out"] = .body(checkOutBody(files.certificate(Self.noProcessesContents, algorithm: .plain)))
        transport.answers["processes/heartbeat"] = .body(refusedBody("process_tracking_not_enabled"))
        clock.advance(to: Self.t0.addingTimeInterval(270))
        await waitForSleep(until: Self.t0.addingTimeInterval(271))
        clock.advance(to: Self.t0.addingTimeInterval(271))
        await waitUntil { transport.paths.count == 5 }
        #expect(transport.paths == ["processes/spawn", "validate", "processes/heartbeat", "validate", "check-out"])
        await first.stop()

        transport.goOffline()
        let second = try manager()
        await second.start()

        guard case .licensed = second.state else {
            Issue.record("The state is \(second.state).")
            return
        }
    }

    @available(macOS 14, iOS 17, *)
    @Test func aValidationThatMatchesTheProcessSettingsKeepsTheFile() async throws {
        let file = try storeFile(Self.processesContents)
        transport.answers["validate"] = .body(Self.matchingProcessesBody)
        transport.answers["processes/spawn"] = .body(Self.spawnedWithoutHeartbeatsBody)
        let manager = try manager()

        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(270))

        #expect(transport.paths == ["processes/spawn", "validate"])
        #expect(try store.load()?.licenseFile == file)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aNetworkFailureDuringARunKeepsTheLicenseUntilTheLeaseEnds() async throws {
        for path in ["claim", "validate", "heartbeat"] {
            transport.answers[path] = .body(Self.validWithoutProcessesBody)
        }
        try storeLicense(processHeartbeatInterval: nil)
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_540))
        transport.goOffline()

        clock.advance(to: Self.t0.addingTimeInterval(3_540))
        await waitForSleep(until: Self.t0.addingTimeInterval(4_440))
        clock.advance(to: Self.t0.addingTimeInterval(4_440))
        await waitForSleep(until: Self.t0.addingTimeInterval(5_340))
        clock.advance(to: Self.t0.addingTimeInterval(5_340))
        await waitForSleep(until: Self.t0.addingTimeInterval(5_400))
        guard case .licensed = manager.state else {
            Issue.record("The state is \(manager.state).")
            return
        }

        clock.advance(to: Self.t0.addingTimeInterval(5_400))
        await waitUntil { manager.state == .unverified(.network(URLError(.notConnectedToInternet))) }

        await waitForSleep(until: Self.t0.addingTimeInterval(6_240))
        transport.answers["heartbeat"] = .body(Self.validWithoutProcessesBody)
        clock.advance(to: Self.t0.addingTimeInterval(6_240))
        await waitUntil { if case .licensed = manager.state { true } else { false } }
    }

    // MARK: stop and quit

    @available(macOS 14, iOS 17, *)
    @Test func stopReleasesTheDeviceSlotAndKeepsTheKey() async throws {
        try storeLicense()
        let manager = try manager()
        await manager.start()

        await manager.stop()
        manager.applicationBecameActive()

        #expect(transport.paths == ["heartbeat", "processes/spawn", "release"])
        #expect(try store.load()?.licenseKey == LicenseFileFactory.licenseKey)
        #expect(clock.sleepDeadlines.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func stopWithoutHeartbeatsReportsTheExit() async throws {
        try storeLicense(heartbeatInterval: nil)
        transport.answers["processes/spawn"] = .body(Self.spawnedWithoutHeartbeatsBody)
        let manager = try manager()
        await manager.start()

        await manager.stop()

        #expect(transport.paths == ["processes/spawn", "processes/exit"])
    }

    @available(macOS 14, iOS 17, *)
    @Test func aStartAfterStopClaimsTheLicenseAgain() async throws {
        try storeLicense(withFile: false)
        let manager = try manager(algorithm: nil)
        await manager.start()
        await manager.stop()
        transport.answers["validate"] = .body(trackedRefusalBody("not_claimed"))

        await manager.start()

        #expect(transport.paths == ["validate", "heartbeat", "processes/spawn", "release", "validate", "claim", "processes/spawn"])
    }

    #if os(macOS)
    @available(macOS 14, iOS 17, *)
    @Test func aQuitReleasesTheDeviceSlot() async throws {
        try storeLicense()
        let manager = try manager()
        await manager.start()

        manager.applicationWillTerminate()

        #expect(transport.paths == ["heartbeat", "processes/spawn", "release"])
        #expect(clock.sleepDeadlines.isEmpty)
    }

    @available(macOS 14, iOS 17, *)
    @Test func aQuitStoresTheTimeThatTheRunLasted() async throws {
        try storeLicense(heartbeatInterval: nil, processHeartbeatInterval: nil)
        transport.goOffline()
        let manager = try manager()
        await manager.start()
        await waitForSleep(until: Self.t0.addingTimeInterval(3_600))

        clock.uptime += 1_200
        manager.applicationWillTerminate()

        #expect(try store.load()?.latestSeenAt == Self.t0.addingTimeInterval(1_200))
    }

    @available(macOS 14, iOS 17, *)
    @Test func aQuitWithoutHeartbeatsReportsTheExit() async throws {
        try storeLicense(heartbeatInterval: nil)
        transport.answers["processes/spawn"] = .body(Self.spawnedWithoutHeartbeatsBody)
        let manager = try manager()
        await manager.start()

        manager.applicationWillTerminate()

        #expect(transport.paths == ["processes/spawn", "processes/exit"])
    }
    #endif
}

func trackedRefusalBody(_ reason: String) -> String {
    validBody
        .replacingOccurrences(of: #""valid":true"#, with: #""valid":false"#)
        .replacingOccurrences(of: #""reason":null"#, with: #""reason":"\#(reason)""#)
}

final class TestNetworkMonitor: NetworkMonitor, @unchecked Sendable {
    private let lock = NSLock()
    private var onAvailable: (@Sendable () -> Void)?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onAvailable != nil
    }

    func start(onAvailable: @escaping @Sendable () -> Void) {
        lock.lock()
        self.onAvailable = onAvailable
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        onAvailable = nil
        lock.unlock()
    }

    func reportAvailable() {
        lock.lock()
        let onAvailable = onAvailable
        lock.unlock()
        onAvailable?()
    }
}
